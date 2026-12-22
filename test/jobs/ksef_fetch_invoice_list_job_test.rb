# frozen_string_literal: true

require "test_helper"

class KsefFetchInvoiceListJobTest < ActiveJob::TestCase
  def setup
    super
    @config_path = File.join(Dir.tmpdir, "ksef_fetch_invoice_list_job_test_#{Process.pid}_#{object_id}.yml")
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
    stub_request(:get, "https://api-test.example/v2/rate-limits").to_return(body: "{}")
    KsefInvoice.delete_all
    clear_enqueued_jobs
  end

  def teardown
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    clear_enqueued_jobs
    super
  end

  def test_scheduled_sync_stores_the_list_before_fetching_xml
    travel_to Time.zone.local(2026, 6, 13, 12)
    metadata = {
      "ksefNumber" => "KSEF-1",
      "invoiceNumber" => "FV/1/2026",
      "issueDate" => "2026-06-13",
      "permanentStorageDate" => "2026-06-13T11:00:00+02:00",
      "seller" => { "name" => "Seller", "nip" => "1234567890" },
      "buyer" => { "identifier" => { "type" => "Nip", "value" => "1111111111" } },
      "netAmount" => "89.12"
    }
    stub_page(0, invoices: [ metadata ]).with(body: {
      "subjectType" => "Subject2", "dateRange" => {
        "dateType" => "PermanentStorage", "from" => "2026-05-14T00:00:00+02:00", "to" => "2026-06-13T23:59:59.999999+02:00"
      }
    })
    xml = "<Faktura><Fa><FaWiersz><P_7>First item</P_7></FaWiersz></Fa></Faktura>"
    stub_request(:get, "https://api-test.example/v2/invoices/ksef/KSEF-1").to_return(body: xml)

    with_auth do
      job = assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ]) do
        KsefFetchInvoiceListJob.perform_now("hento-testowe")
      end
      assert_nil job.scheduled_at
      record = KsefInvoice.find_by!(ksef_number: "KSEF-1")
      assert_equal "FV/1/2026", record.invoice_number
      assert_equal "Seller", record.seller_name
      assert_equal "1111111111", record.buyer_nip
      assert_nil record.xml_fetched_at
      perform_enqueued_jobs(only: KsefFetchMissingInvoiceDetailsJob)
      record.reload
      assert_equal xml, record.xml
      assert_equal "First item", record.items.first.fetch("description")
      assert_equal "89.12", record.net_amount
      assert_equal metadata, record.raw_metadata
      assert_no_enqueued_jobs do
        KsefFetchInvoiceListJob.perform_now("hento-testowe")
      end
      assert_equal xml, record.reload.xml
      assert_equal 1, KsefInvoice.count
    end
  end

  def test_manual_sync_resumes_after_quota_exhaustion_on_the_next_page
    travel_to Time.zone.local(2026, 3, 5, 12)
    15.times do |index|
      KsefApiQuotaEvent.create!(host: "api-test.example", nip: "1111111111", request_type: "invoiceMetadata",
        occurred_at: (15 - index).seconds.ago)
    end
    dates = { from_date: "2026-02-01", to_date: "2026-02-15" }
    first = stub_page(0, invoices: [ { ksefNumber: "KSEF-1" } ], hasMore: true)
    second = stub_page(1, invoices: [ { ksefNumber: "KSEF-2" } ]).with do |request|
      range = JSON.parse(request.body).fetch("dateRange")
      range["from"] == "2026-02-01T00:00:00+01:00" && range["to"] == "2026-02-15T23:59:59.999999+01:00"
    end

    with_auth do
      assert_enqueued_with(job: KsefFetchInvoiceListJob, at: 46.seconds.from_now) do
        KsefFetchInvoiceListJob.perform_now("hento-testowe", **dates)
      end
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ "hento-testowe" ])
      assert_equal [ "KSEF-1" ], KsefInvoice.pluck(:ksef_number)
      travel 46.seconds
      perform_enqueued_jobs(only: KsefFetchInvoiceListJob)
    end

    assert_requested first, times: 1
    assert_requested second, times: 1
    assert_equal %w[KSEF-1 KSEF-2], KsefInvoice.order(:ksef_number).pluck(:ksef_number)
  end

  def test_long_ranges_are_split_and_truncated_results_restart_at_the_last_storage_timestamp
    cursor = "2026-01-08T13:10:11.123456Z"
    starts = []
    ends = []
    stub_page(0).to_return(
      { body: { invoices: [ { ksefNumber: "KSEF-1", permanentStorageDate: cursor } ], hasMore: true, isTruncated: true }.to_json },
      { body: { invoices: [ { ksefNumber: "KSEF-2" } ] }.to_json },
      { body: { invoices: [] }.to_json }
    ).with do |request|
      range = JSON.parse(request.body).fetch("dateRange")
      starts << range.fetch("from")
      ends << range.fetch("to")
      true
    end

    with_auth do
      KsefFetchInvoiceListJob.perform_now("hento-testowe", from_date: "2026-01-01", to_date: "2026-05-01")
    end

    assert_equal [ "2026-01-01T00:00:00+01:00", cursor, "2026-04-10T00:00:00+02:00" ], starts
    assert_equal "2026-04-09T23:59:59.999999+02:00", ends.first
    assert_equal "2026-05-01T23:59:59.999999+02:00", ends.last
    assert_equal 2, KsefInvoice.count
  end

  def test_retry_after_truncation_resumes_at_the_cursor_and_keeps_each_invoice_once
    travel_to Time.zone.local(2026, 3, 5, 12)
    cursor = "2026-02-08T13:10:11.123456Z"
    boundary = { ksefNumber: "KSEF-A", permanentStorageDate: cursor }
    starts = []
    stub_page(0).to_return(
      { body: { invoices: [ boundary ], hasMore: true, isTruncated: true }.to_json },
      { status: 429, headers: { "Retry-After" => "37" } },
      { body: { invoices: [ boundary, { ksefNumber: "KSEF-B" } ], hasMore: false }.to_json }
    ).with do |request|
      starts << JSON.parse(request.body).dig("dateRange", "from")
      true
    end

    with_auth do
      assert_enqueued_with(job: KsefFetchInvoiceListJob, at: 38.seconds.from_now) do
        KsefFetchInvoiceListJob.perform_now("hento-testowe", from_date: "2026-02-01", to_date: "2026-02-15")
      end
      assert_equal [ "KSEF-A" ], KsefInvoice.pluck(:ksef_number)
      travel 38.seconds
      perform_enqueued_jobs(only: KsefFetchInvoiceListJob)
    end

    assert_equal [ "2026-02-01T00:00:00+01:00", cursor, cursor ], starts
    assert_equal %w[KSEF-A KSEF-B], KsefInvoice.order(:ksef_number).pluck(:ksef_number)
  end

  def test_history_covers_empty_windows_once_newest_first_and_fills_gaps_after_downtime
    travel_to Time.zone.local(2022, 9, 1, 12)
    profile = Profile.find("hento-testowe")
    queries = []
    stub_page(0, invoices: []).with do |request|
      range = JSON.parse(request.body).fetch("dateRange")
      queries << range.values_at("from", "to").map { |value| value.first(10) }
      true
    end

    with_auth do
      KsefFetchInvoiceListJob.perform_now(profile.id)
      KsefFetchInvoiceListJob.perform_now(profile.id, from_date: "2022-01-15", to_date: "2022-01-20")
      KsefInvoiceHistoryJob.perform_now(profile.id)
      assert_equal [
        %w[2022-08-02 2022-09-01], %w[2022-01-15 2022-01-20], %w[2022-04-25 2022-08-01],
        %w[2022-01-21 2022-04-24], %w[2022-01-01 2022-01-14]
      ], queries
      assert Invoices::SyncProgress.new(profile).complete?
      queries.clear
      KsefInvoiceHistoryJob.perform_now(profile.id)
      assert_empty queries

      travel 45.days
      KsefFetchInvoiceListJob.perform_now(profile.id)
      KsefInvoiceHistoryJob.perform_now(profile.id)
      assert_equal [ %w[2022-09-16 2022-10-16], %w[2022-09-01 2022-09-15] ], queries
      assert_equal [ [ Date.new(2022, 1, 1), Date.yesterday ] ], Invoices::SyncProgress.new(profile).ranges
    end
  end

  def test_history_resumes_saved_cursor_and_offset_after_a_quota_pause_even_if_the_retry_is_lost
    travel_to Time.zone.local(2022, 3, 5, 12)
    profile = Profile.find("hento-testowe")
    cursor = "2022-01-08T13:10:11.123456Z"
    stub_page(0).to_return(
      { body: { invoices: [ { ksefNumber: "A", permanentStorageDate: cursor } ], hasMore: true, isTruncated: true }.to_json },
      { body: { invoices: [ { ksefNumber: "A" }, { ksefNumber: "B" } ], hasMore: true }.to_json }
    )
    second = stub_page(1).with { |request| JSON.parse(request.body).dig("dateRange", "from") == cursor }
      .to_return({ status: 429, headers: { "Retry-After" => "37" } }, { body: { invoices: [ { ksefNumber: "C" } ] }.to_json })
    with_auth do
      assert_enqueued_with(job: KsefInvoiceHistoryJob, at: 38.seconds.from_now) do
        KsefInvoiceHistoryJob.perform_now(profile.id)
      end
      assert_enqueued_with(job: KsefFetchMissingInvoiceDetailsJob, args: [ profile.id ])
      progress = Invoices::SyncProgress.new(profile)
      assert_equal 0, progress.checked_days
      assert_equal 1, progress.window.page_offset
      assert_equal cursor, progress.window.cursor
      clear_enqueued_jobs
      assert_no_enqueued_jobs { KsefInvoiceHistoryJob.perform_now(profile.id) }
      travel 38.seconds
      KsefInvoiceHistoryJob.perform_now(profile.id)
      assert_nil KsefInvoiceSyncRange.next_window(profile)
    end
    assert_requested second, times: 2
    assert_equal %w[A B C], KsefInvoice.for_profile(profile).order(:ksef_number).pluck(:ksef_number)
  end

  def test_failed_or_malformed_history_page_is_never_counted_as_an_empty_window
    travel_to Time.zone.local(2022, 3, 5, 12)
    profile = Profile.find("hento-testowe")
    stub_page(0).to_return({ body: "{}" }, { body: { invoices: [] }.to_json })
    with_auth do
      assert_raises(Ksef::InvoiceError) { KsefInvoiceHistoryJob.perform_now(profile.id) }
      progress = Invoices::SyncProgress.new(profile)
      assert progress.window.failed_at
      assert_empty progress.ranges
      KsefInvoiceHistoryJob.perform_now(profile.id)
      assert_nil KsefInvoiceSyncRange.next_window(profile)
    end
  end

  private

  def stub_page(offset, **payload)
    request = stub_request(:post, "https://api-test.example/v2/invoices/query/metadata?pageSize=100&sortOrder=Asc&pageOffset=#{offset}")
    request.to_return(body: payload.to_json) if payload.any?
    request
  end

  def with_auth(&block)
    auth = Object.new
    auth.define_singleton_method(:authenticate) { { access_token: "access-token" } }
    Ksef::Auth.stub(:new, auth, &block)
  end
end
