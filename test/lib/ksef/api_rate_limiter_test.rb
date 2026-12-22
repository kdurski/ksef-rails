# frozen_string_literal: true

require "test_helper"

class ApiRateLimiterTest < ActiveSupport::TestCase
  HOST = "api-test.example"
  XML = "GET /invoices/ksef/KSEF-1"
  LIST = "POST /invoices/query/metadata?pageOffset=0"
  LOGIN = "POST /auth/challenge"

  def setup
    super
    @start = Time.zone.local(2026, 6, 13, 12, 0, 15)
    travel_to @start
    @limiter = limiter
  end

  def test_downloads_share_the_rolling_window_across_document_ids_and_profiles_but_not_hosts_or_nips
    8.times { |id| @limiter.reserve!("GET /invoices/ksef/#{id}") }
    event = KsefApiQuotaEvent.last
    assert_equal "1111111111", event.nip
    assert_equal "invoiceDownload", event.request_type

    travel_to @start + 0.9.seconds, with_usec: true
    assert_blocked_until @start + 1.second, limiter(nip: "1111111111")
    assert_equal 8, KsefApiQuotaEvent.count

    @limiter.reserve!(LIST)
    @limiter.reserve!(LOGIN)
    limiter(nip: "2222222222").reserve!(XML)
    limiter(host: "api.example").reserve!(XML)
    travel_to @start + 1.second
    @limiter.reserve!(XML)
  end

  def test_hourly_limit_stays_in_force_even_after_the_minute_reopens
    4.times do |minute|
      2.times do |second|
        travel_to @start + minute.minutes + second.seconds
        8.times { @limiter.reserve!(XML) }
      end
      if minute < 3
        assert_blocked_until @start + (minute + 1).minutes
      end
    end
    assert_equal 64, KsefApiQuotaEvent.count
    assert_blocked_until @start + 1.hour
    travel_to @start + 1.hour - 1.second
    assert_blocked_until @start + 1.hour
    @limiter.reserve!(LIST)
    travel_to @start + 1.hour
    @limiter.reserve!(XML)
  end

  def test_metadata_pages_share_their_own_hourly_limit
    20.times do |page|
      travel_to @start + page.minutes
      @limiter.reserve!("POST /invoices/query/metadata?pageOffset=#{page}")
    end
    assert_blocked_until @start + 1.hour, @limiter, LIST
    @limiter.reserve!(XML)
    @limiter.reserve!("GET /rate-limits")
    @limiter.reserve!("POST /auth/token/redeem")
  end

  def test_history_leaves_two_hourly_metadata_requests_for_recent_invoices
    history = Ksef::ApiRateLimiter.new(host: HOST, nip: "1111111111", history: true)
    18.times do |index|
      travel_to @start + index.minutes
      history.reserve!(LIST)
    end
    assert_blocked_until @start + 1.hour, history, LIST
    2.times { @limiter.reserve!(LIST) }
    assert_blocked_until @start + 1.hour, @limiter, LIST
  end

  def test_fresh_limits_are_cached_and_reused_by_other_workers_and_refreshed_after_15_minutes
    client = Ksef::Client.new(host: HOST, access_token: "mock", rate_limiter: @limiter)
    request = stub_request(:get, "https://#{HOST}/v2/rate-limits").with(headers: { "Authorization" => "Bearer mock" })
      .to_return(
        { body: { invoiceDownload: { perSecond: 1, perMinute: 4, perHour: 4 } }.to_json },
        { body: { invoiceDownload: { perSecond: 20, perMinute: 20, perHour: -1 } }.to_json }
      )
    @limiter.refresh!(client)
    limiter.refresh!(client)
    assert_requested request, times: 1
    @limiter.reserve!(XML)
    assert_blocked_until @start + 1.second, limiter

    travel 15.minutes
    limiter.refresh!(client)
    assert_requested request, times: 2
    20.times { @limiter.reserve!(XML) }
    assert_blocked_until Time.current + 1.minute
  end

  def test_anonymous_and_global_caps_are_shared_across_nips_for_one_host
    set_limits(anonymous: { perSecond: 2 }, global: { perMinute: 3 })
    other = limiter(nip: "2222222222")
    @limiter.reserve!(LOGIN)
    other.reserve!("GET /security/public-key-certificates")
    assert_blocked_until @start + 1.second, other, "GET /auth/reference"
    @limiter.reserve!(XML)
    assert_blocked_until @start + 1.minute, other, LIST
    limiter(host: "api.example").reserve!(LIST)
  end

  def test_retry_after_survives_refresh_and_a_different_worker_without_blocking_metadata
    error = assert_raises(Ksef::ApiRateLimiter::LimitExceeded) { @limiter.throttle!(XML, "37") }
    assert_equal @start + 37.seconds, error.retry_at
    set_limits(invoiceDownload: { perSecond: 8 })
    assert_blocked_until @start + 37.seconds, limiter
    limiter.reserve!(LIST)
    travel 37.seconds
    limiter.reserve!(XML)
  end

  def test_missing_retry_after_falls_back_to_one_minute
    assert_raises(Ksef::ApiRateLimiter::LimitExceeded) { @limiter.throttle!(LOGIN, nil) }
    assert_blocked_until @start + 1.minute, limiter(nip: "2222222222"), LOGIN
  end

  def test_invalid_or_unavailable_limits_do_not_disable_the_defaults
    set_limits(invoiceDownload: { perSecond: "oops", perMinute: 0 })
    set_limits(error: "unavailable")
    8.times { @limiter.reserve!(XML) }
    assert_blocked_until @start + 1.second
  end

  def test_short_pause_reuses_the_client_and_rechecks_quota_before_transmitting
    client = Ksef::Client.new(host: HOST, rate_limiter: @limiter)
    requests = stub_request(:get, "https://#{HOST}/v2/invoices/ksef/KSEF-1").to_return(body: "<Faktura/>")
    8.times { @limiter.reserve!(XML) }
    client.stub(:sleep, ->(delay) { travel_to @start + delay, with_usec: true }) do
      assert_equal "<Faktura/>", client.get_xml("/invoices/ksef/KSEF-1")
    end
    assert_requested requests, times: 1
    assert_equal 9, KsefApiQuotaEvent.count
    assert_operator Time.current, :>=, @start + 1.second
  end

  def test_transport_retries_reserve_a_slot_for_each_attempt
    client = Ksef::Client.new(host: HOST, rate_limiter: @limiter)
    stub_request(:get, "https://#{HOST}/v2/invoices/ksef/KSEF-1").to_return(status: 503).then.to_return(body: "<Faktura/>")
    client.stub(:sleep, nil) do
      assert_equal "<Faktura/>", client.get_xml("/invoices/ksef/KSEF-1")
    end
    assert_equal 2, KsefApiQuotaEvent.where(request_type: "invoiceDownload").count
  end

  private

  def limiter(host: HOST, nip: "111-111-11-11")
    Ksef::ApiRateLimiter.new(host:, nip:)
  end

  def assert_blocked_until(expected, subject = @limiter, request_type = XML)
    error = assert_raises(Ksef::ApiRateLimiter::LimitExceeded) { subject.reserve!(request_type) }
    assert_equal expected, error.retry_at
  end

  def set_limits(payload)
    client = Minitest::Mock.new
    client.expect(:get, payload.deep_stringify_keys, [ "/rate-limits" ])
    @limiter.refresh!(client)
    client.verify
  end
end
