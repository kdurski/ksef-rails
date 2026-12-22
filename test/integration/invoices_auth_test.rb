# frozen_string_literal: true

require "test_helper"
require "csv"

class InvoicesAuthTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  def setup
    super
    @config_path = File.join(Dir.tmpdir, "invoices_auth_test_#{Process.pid}_#{object_id}.yml")
    File.write(@config_path, <<~YAML)
      profiles:
        - name: "Test"
          id: "test"
          nip: "111-111-11-11"
          token: "seed-token"
          host: "api-test.example"
    YAML
    Profile.config_file = @config_path
    @profile = Profile.find("test")
    @invoice = store_invoice("LOCAL")
  end

  def teardown
    assert_not_requested :any, %r{\Ahttps?://}
  ensure
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    super
  end

  def test_anonymous_requests_cannot_read_or_sync_invoices
    assert_no_enqueued_jobs do
      get invoices_path
      assert_redirected_to new_session_path

      get sync_progress_invoices_path
      assert_redirected_to new_session_path

      get invoice_path(@invoice.ksef_number)
      assert_redirected_to new_session_path

      get download_csv_invoices_path(format: :csv)
      assert_response :unauthorized

      get xml_invoice_path(@invoice.ksef_number)
      assert_response :unauthorized

      get download_invoice_path(@invoice.ksef_number, format: :xml)
      assert_response :unauthorized

      post sync_invoices_path
      assert_redirected_to new_session_path
    end
  end

  def test_expired_session_loses_access_to_previously_visible_local_data
    sign_in
    get invoices_path
    assert_response :success
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_select "meta[name='turbo-cache-control'][content='no-cache']"
    assert_includes response.body, @invoice.invoice_number

    travel 16.minutes do
      get invoices_path
      assert_redirected_to new_session_path
    end

    get root_path
    assert_redirected_to new_session_path
  end

  def test_expired_session_cannot_download_local_xml
    sign_in
    travel 16.minutes do
      get xml_invoice_path(@invoice.ksef_number)
      assert_response :unauthorized
      refute_includes response.body, @invoice.xml
    end
  end

  def test_expired_session_cannot_request_a_sync
    sign_in
    travel 16.minutes do
      assert_no_enqueued_jobs do
        post sync_invoices_path
      end
      assert_redirected_to new_session_path
    end
  end

  def test_dashboard_excludes_other_profiles_hosts_and_nips
    store_invoice("OTHER-HOST", host: "another.example")
    store_invoice("OTHER-NIP", nip: "2222222222")
    store_invoice("OTHER-PROFILE").update!(profile_id: "another-profile")
    sign_in

    get root_path
    assert_response :success
    assert_select "a[aria-current=date]", text: /1/
    assert_select "a[href=?]", invoice_path("LOCAL")
    refute_includes response.body, "FV/OTHER"
    assert_includes response.body, "XML ready · 1 of 1"
  end

  def test_list_and_csv_are_scoped_by_both_host_and_normalized_nip
    store_invoice("OTHER-HOST", host: "another.example")
    store_invoice("OTHER-NIP", nip: "2222222222")
    sign_in

    get invoices_path
    assert_response :success
    assert_includes response.body, @invoice.invoice_number
    refute_includes response.body, "FV/OTHER-HOST"
    refute_includes response.body, "FV/OTHER-NIP"

    get download_csv_invoices_path(format: :csv)
    assert_response :success
    assert_equal [ "Seller LOCAL" ], CSV.parse(response.body, headers: true)["Seller name"]
  end

  def test_detail_and_xml_endpoints_treat_out_of_scope_numbers_as_unknown
    store_invoice("OTHER-HOST", host: "another.example")
    store_invoice("OTHER-NIP", nip: "2222222222")
    sign_in

    %w[OTHER-HOST OTHER-NIP UNKNOWN].each do |number|
      get invoice_path(number)
      assert_response :not_found

      get xml_invoice_path(number)
      assert_response :not_found

      get download_invoice_path(number)
      assert_response :not_found
    end
  end

  def test_session_cannot_read_or_sync_a_reassigned_profile
    sign_in
    replacement = Profile.new(
      id: @profile.id, name: @profile.name, host: @profile.host, nip: "2222222222", token: "other-token"
    )

    Profile.stub(:all, [ replacement ]) do
      get root_path
      assert_response :forbidden

      get invoices_path
      assert_response :forbidden

      assert_no_enqueued_jobs do
        post sync_invoices_path
      end
      assert_response :forbidden
    end
  end

  def test_profiles_with_the_same_host_and_nip_have_separate_local_documents
    other = Profile.new(id: "another", name: "Other", host: @profile.host, nip: @profile.nip, token: "other-token")
    KsefInvoice.upsert_from_ksef_invoice!({
      "ksefNumber" => @invoice.ksef_number, "invoiceNumber" => "Other copy", "issueDate" => Date.current.iso8601
    }, profile: other)
    KsefInvoice.upsert_from_ksef_invoice!({
      "ksefNumber" => "PRIVATE", "invoiceNumber" => "Other invoice", "issueDate" => Date.current.iso8601
    }, profile: other)

    sign_in
    get invoices_path
    assert_response :success
    assert_includes response.body, @invoice.invoice_number
    refute_includes response.body, "Other copy"
    refute_includes response.body, "Other invoice"

    get xml_invoice_path(@invoice.ksef_number)
    assert_equal @invoice.xml, response.body
    get invoice_path("PRIVATE")
    assert_response :not_found
  end

  private

  def sign_in
    post sessions_path, params: { profile_id: @profile.id }
    login_request = KsefLoginRequest.last
    login_request.complete_success!(access_token: "session-token", valid_until: 15.minutes.from_now.iso8601)
    get finalize_session_path(login_request)
    assert_redirected_to root_path
  end

  def store_invoice(number, host: @profile.host, nip: @profile.nip)
    # A configured profile ID can be reused after a change of environment or NIP.
    profile = Profile.new(id: @profile.id, name: @profile.name, host: host, nip: nip, token: @profile.token)
    invoice = KsefInvoice.upsert_from_ksef_invoice!({
      "ksefNumber" => number,
      "invoiceNumber" => "FV/#{number}",
      "issueDate" => Date.current.iso8601,
      "seller" => { "name" => "Seller #{number}" }
    }, profile: profile)
    invoice.update!(xml: "<Faktura><Fa><P_2>FV/#{number}</P_2></Fa></Faktura>", xml_fetched_at: Time.current)
    invoice
  end
end
