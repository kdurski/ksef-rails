# frozen_string_literal: true

require "test_helper"

class KsefFetchMissingInvoiceDetailsJobTest < ActiveJob::TestCase
  def setup
    super
    @config_path = File.join(Dir.tmpdir, "ksef_fetch_missing_invoice_details_job_test_#{Process.pid}_#{object_id}.yml")
    File.write(@config_path, <<~YAML)
      settings:
        default_host: "api.default.example"
      profiles:
        - name: "HENTO (testowe)"
          id: "hento-testowe"
          nip: "1111111111"
          token: "seed-token"
          host: "api-test.example"
    YAML
    Profile.config_file = @config_path
    KsefInvoice.delete_all
    KsefApiRateLimit.delete_all
    KsefApiQuotaEvent.delete_all
    stub_request(:get, "https://api-test.example/v2/rate-limits").to_return(body: "{}")
    clear_enqueued_jobs
  end

  def teardown
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    clear_enqueued_jobs
    super
  end

  def test_fetches_missing_xml_once
    create_invoice("KSEF-1")
    fetched = 0
    auth = Minitest::Mock.new
    auth.expect(:authenticate, { access_token: "access-token", valid_until: "2026-06-13T12:00:00Z" })

    Ksef::Auth.stub(:new, auth) do
      Ksef::Models::Invoice.stub(:find, ->(ksef_number:, client:) {
        fetched += 1
        assert_equal "KSEF-1", ksef_number
        assert_kind_of Ksef::Client, client
        Ksef::Models::Invoice.new(
          "ksefNumber" => ksef_number,
          "invoiceNumber" => "FV/XML",
          "xml" => "<Invoice>ok</Invoice>"
        )
      }) do
        KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
      end
    end

    auth.verify
    assert_equal 1, fetched
    record = KsefInvoice.find_by!(ksef_number: "KSEF-1")
    assert_equal "<Invoice>ok</Invoice>", record.xml
    assert_not_nil record.xml_fetched_at

    Ksef::Auth.stub(:new, ->(*) { raise "should not authenticate when nothing is due" }) do
      KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
    end
  end

  def test_rate_limit_exhaustion_reschedules_job
    create_invoice("KSEF-1")
    retry_at = 5.minutes.from_now
    error = Ksef::ApiRateLimiter::LimitExceeded.new(retry_at)
    auth = Object.new
    auth.define_singleton_method(:authenticate) { raise error }

    Ksef::Auth.stub(:new, auth) do
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ], at: retry_at + 1.second) do
        KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
      end
    end
  end

  def test_binary_http_body_with_polish_text_round_trips_through_postgresql_without_changing_bytes
    invoice = create_invoice("KSEF-PL")
    xml = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Faktura><Fa><FaWiersz><P_7>Łódź – usługą objęto całą sieć</P_7></FaWiersz></Fa></Faktura>
    XML
    stub_request(:get, "https://api-test.example/v2/invoices/ksef/KSEF-PL")
      .to_return(body: xml.b, headers: { "Content-Type" => "application/xml" })

    with_one_authentication { KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe") }

    assert_not_nil invoice.reload.xml_fetched_at
    assert_equal Encoding::UTF_8, invoice.xml.encoding
    assert_equal xml.b, invoice.xml.b
    assert_equal "Łódź – usługą objęto całą sieć", invoice.items.first.fetch("description")
  end

  def test_invalid_utf8_does_not_store_corrupt_xml_or_stop_the_batch
    invalid = create_invoice("KSEF-INVALID")
    valid = create_invoice("KSEF-VALID")
    stub_request(:get, "https://api-test.example/v2/invoices/ksef/KSEF-INVALID")
      .to_return(body: "<Faktura>\xC5</Faktura>".b)
    stub_request(:get, "https://api-test.example/v2/invoices/ksef/KSEF-VALID")
      .to_return(body: "<Faktura/>".b)

    with_one_authentication { KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe") }

    assert_nil invalid.reload.xml
    assert_equal 1, invalid.xml_fetch_attempts
    assert_match(/UTF-8/, invalid.last_sync_error)
    assert_equal "<Faktura/>", valid.reload.xml
  end

  def test_downloads_available_xml_in_one_session_and_resumes_when_the_minute_window_opens
    travel_to Time.zone.local(2026, 6, 13, 12)
    17.times { |index| create_invoice("KSEF-#{index + 1}") }
    limits = stub_request(:get, "https://api-test.example/v2/rate-limits").to_return(
      body: { invoiceDownload: { perSecond: 16, perMinute: 16, perHour: 64 } }.to_json
    )
    downloads = stub_request(:get, %r{\Ahttps://api-test\.example/v2/invoices/ksef/KSEF-\d+\z})
      .to_return(body: "<Faktura><Fa><P_2>FV/LOCAL</P_2></Fa></Faktura>")
    retry_at = 1.minute.from_now + 1.second

    with_one_authentication do
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ], at: retry_at) do
        KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
      end
    end
    assert_requested downloads, times: 16
    assert_equal 1, KsefInvoice.missing_xml.count
    assert_equal 0, KsefInvoice.missing_xml.sole.xml_fetch_attempts

    travel_to retry_at
    with_one_authentication do
      perform_enqueued_jobs(only: KsefFetchMissingInvoiceDetailsJob, at: Time.current)
    end
    assert_requested limits, times: 1
    assert_requested downloads, times: 17
    assert_empty KsefInvoice.missing_xml
    assert_no_enqueued_jobs
  end

  def test_http_429_honors_retry_after_without_counting_a_document_failure
    travel_to Time.zone.local(2026, 6, 13, 12)
    invoice = create_invoice("KSEF-1")
    download = stub_request(:get, "https://api-test.example/v2/invoices/ksef/KSEF-1")
      .to_return(status: 429, headers: { "Retry-After" => "37" }, body: "")

    with_one_authentication do
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ], at: 38.seconds.from_now) do
        KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
      end
    end
    assert_requested download, times: 1
    assert_nil invoice.reload.xml_fetched_at
    assert_nil invoice.last_sync_error
    assert_equal 0, invoice.xml_fetch_attempts
  end

  def test_an_exhausted_local_download_window_defers_without_authenticating
    travel_to Time.zone.local(2026, 6, 13, 12)
    create_invoice("KSEF-1")
    oldest = 16.seconds.ago
    16.times do |index|
      KsefApiQuotaEvent.create!(
        host: "api-test.example", nip: "1111111111", request_type: "invoiceDownload", occurred_at: oldest + index.seconds
      )
    end

    Ksef::Auth.stub(:new, ->(*) { raise "should not authenticate while the download quota is exhausted" }) do
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ], at: oldest + 61.seconds) do
        KsefFetchMissingInvoiceDetailsJob.perform_now("hento-testowe")
      end
    end
    assert_not_requested :any, %r{\Ahttps://api-test\.example/}
  end

  private

  def with_one_authentication(&block)
    auth = Minitest::Mock.new
    auth.expect(:authenticate, { access_token: "access-token", valid_until: 15.minutes.from_now.iso8601 })
    Ksef::Auth.stub(:new, auth, &block)
    auth.verify
  end

  def create_invoice(ksef_number)
    KsefInvoice.create!(
      profile_id: "hento-testowe",
      profile_name: "HENTO (testowe)",
      host: "api-test.example",
      nip: "1111111111",
      ksef_number: ksef_number,
      invoice_number: "FV/LOCAL"
    )
  end
end
