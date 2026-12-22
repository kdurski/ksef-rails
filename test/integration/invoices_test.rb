# frozen_string_literal: true

require "test_helper"
require "csv"

class InvoicesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  def setup
    super
    travel_to Time.zone.local(2026, 4, 18, 12)
    @config_path = File.join(Dir.tmpdir, "invoices_test_#{Process.pid}_#{object_id}.yml")
    File.write(@config_path, <<~YAML)
      profiles:
        - name: "Test"
          id: "test"
          nip: "1111111111"
          token: "seed-token"
          host: "api-test.example"
    YAML
    Profile.config_file = @config_path
    @profile = Profile.find("test")

    post sessions_path, params: { profile_id: @profile.id }
    login_request = KsefLoginRequest.last
    login_request.complete_success!(access_token: "session-token", valid_until: 1.hour.from_now.iso8601)
    get finalize_session_path(login_request)
    assert_redirected_to root_path
  end

  def teardown
    assert_not_requested :any, %r{\Ahttps?://}
  ensure
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    super
  end

  def test_dashboard_uses_local_months_in_warsaw_and_marks_unchecked_dates
    store_invoice("MARCH", issued: "2026-03-31", stored: "2026-03-31T21:59:59Z")
    store_invoice("APRIL", issued: "2026-03-31", stored: "2026-03-31T22:00:00Z")
    store_invoice("LEGACY", issued: "2026-04-04")
    store_invoice("FUTURE", issued: "2026-04-19")
    KsefInvoiceSyncRange.record_completion!(@profile, Date.new(2026, 4, 1), Date.yesterday)

    assert_no_enqueued_jobs do
      get root_path
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "a[aria-current=date][aria-label=?]", "April 2026 · 2 invoices"
      assert_select "a[aria-label=?][href=?]", "March 2026 · 1 invoice · Some dates unchecked", root_path(year: 2026, month: 3)
      assert_select "a[aria-label='Next month']:not([href])"
      assert_invoice_order "LEGACY", "APRIL"

      get root_path(year: 2026, month: 3)
      march = { range: "month", year: 2026, month: 3 }
      assert_select "a[href=?]", invoices_path(march), text: /View invoices/
      assert_select "a[href=?]", download_csv_invoices_path(**march, format: :csv)
      assert_select "a[href=?]", invoice_path("KSEF-MARCH", march)
      assert_invoice_order "MARCH"
    end
  end

  def test_dashboard_keeps_currencies_separate_and_groups_signed_corrections_by_supplier_nip
    store_invoice("FIRST", seller: "Acme")
    store_invoice("SECOND", seller: "Beta").update!(seller_nip: "2222222222")
    store_invoice("KOR", seller: "Acme Ltd", issued: "2026-04-11").update!(
      seller_nip: "123-456-78-90", gross_amount: "-12.30", net_amount: "-10.00", vat_amount: "-2.30", invoice_type: "Kor"
    )
    store_invoice("EURO").update!(currency: "EUR", gross_amount: "10.10", net_amount: "10.10", vat_amount: nil)
    store_invoice("UNKNOWN").update!(currency: nil)

    get root_path
    assert_response :success
    assert_select "section", text: /Gross purchases.*233\.70\s+PLN.*Net\s+190\.00.*VAT\s+43\.70.*10\.10\s+EUR.*VAT\s+—/m
    assert_select "p", text: /1 invoice without currency/
    assert_select "ol:first-of-type li", count: 2
    assert_select "ol:first-of-type li:first-child", text: /Beta.*123\.00/m
    assert_select "ol:first-of-type li:last-child", text: /Acme Ltd.*110\.70.*2 invoices/m
    assert_select "a[href=?]", invoice_path("KSEF-KOR"), text: /Correction/
  end

  def test_dashboard_handles_empty_months_and_history_boundaries
    get root_path(year: 2022, month: 1)
    assert_response :success
    assert_select "a[aria-label='Previous month']:not([href])"
    assert_select "a[aria-current=date][aria-label=?]", "January 2022 · 0 invoices · Some dates unchecked"
    assert_select "h4", text: /No local invoices/
    assert_select "a", text: /Export CSV/, count: 0

    get root_path(year: 2026, month: 5)
    assert_select "h2", text: "April 2026"
  end

  def test_list_and_csv_use_the_same_local_storage_dates_and_order
    store_invoice("OLDER", issued: "2026-04-04", stored: "2026-04-09T08:00:00+02:00")
    store_invoice("LEGACY", issued: "2026-04-10")
    store_invoice("NEWER", issued: "2026-03-30", stored: "2026-04-12T08:00:00+02:00")
    store_invoice("LAST-MONTH", issued: "2026-03-31", stored: "2026-03-31T21:59:59Z")

    assert_no_enqueued_jobs do
      get invoices_path
      assert_response :success
      assert_invoice_order "NEWER", "LEGACY", "OLDER"
      assert_select "a[href=?]", download_csv_invoices_path(format: :csv)

      get download_csv_invoices_path(format: :csv)
      assert_response :success
      assert_equal "text/csv", response.media_type
      assert_equal "utf-8", response.charset
      assert_includes response.headers["Content-Disposition"], "attachment"
      assert_includes response.headers["Content-Disposition"], "invoices-2026-04-18.csv"

      rows = CSV.parse(response.body, headers: true)
      assert_equal [
        "Invoice issue date",
        "Seller name",
        "Net total amount (excluding VAT)",
        "Total amount including VAT",
        "Currency"
      ], rows.headers
      assert_equal [ "Seller NEWER", "Seller LEGACY", "Seller OLDER" ], rows["Seller name"]
      assert_equal [ "2026-03-30", "Seller NEWER", "100.00", "123.00", "PLN" ], rows[0].fields
    end
  end

  def test_sync_saves_both_pages_for_the_local_list_and_csv
    records = (1..101).map do |n|
      {
        "ksefNumber" => "KSEF-#{n}", "invoiceNumber" => "FV/#{n}",
        "issueDate" => "2026-04-10", "permanentStorageDate" => (Time.zone.local(2026, 4, 10) + n.seconds).iso8601,
        "seller" => { "name" => "Seller #{n}" }
      }
    end
    auth = Minitest::Mock.new
    auth.expect(:authenticate, {})
    client = Minitest::Mock.new
    client.expect(:get, {}, [ "/rate-limits" ])
    records.each_slice(100).with_index do |page, offset|
      path = "/invoices/query/metadata?pageSize=100&sortOrder=Asc&pageOffset=#{offset}"
      client.expect(:post, { "invoices" => page, "hasMore" => offset.zero? }, [ path, Hash ])
    end

    Ksef::Client.stub(:new, client) do
      Ksef::Auth.stub(:new, auth) { KsefFetchInvoiceListJob.perform_now(@profile.id) }
    end
    auth.verify
    client.verify
    assert_equal 101, KsefInvoice.for_profile(@profile).count

    assert_no_enqueued_jobs do
      get invoices_path
      assert_response :success
      assert_invoice_order(*(1..101).to_a.reverse)
      get download_csv_invoices_path(format: :csv)
      assert_response :success
      assert_equal 101.downto(1).map { |n| "Seller #{n}" }, CSV.parse(response.body, headers: true)["Seller name"]
    end
  end

  def test_default_and_previous_month_filters_use_warsaw_midnight
    store_invoice("MARCH", issued: "2026-03-31", stored: "2026-03-31T21:59:59Z")
    store_invoice("APRIL", issued: "2026-03-31", stored: "2026-03-31T22:00:00Z")

    get invoices_path
    assert_response :success
    assert_invoice_order "APRIL"

    get invoices_path(range: "last_month")
    assert_response :success
    assert_invoice_order "MARCH"
    assert_select "a[href=?]", download_csv_invoices_path(range: "last_month", format: :csv)
  end

  def test_month_arrows_respect_history_limits_and_the_end_of_a_custom_range
    assert_no_enqueued_jobs do
      get invoices_path(range: "month", year: 2022, month: 1)
      assert_select "a[aria-label='Previous month'][aria-disabled='true']:not([href])"
      assert_select "a[aria-label='Next month'][href=?]", invoices_path(range: "month", year: 2022, month: 2)

      get invoices_path(range: "custom", from_date: "2025-12-28", to_date: "2026-01-03")
      assert_select "a[aria-label='Previous month'][href=?]", invoices_path(range: "month", year: 2025, month: 12)
      assert_select "a[aria-label='Next month'][href=?]", invoices_path(range: "month", year: 2026, month: 2)

      get invoices_path(range: "last_30_days")
      assert_select "a[aria-label='Previous month'][href=?]", invoices_path(range: "month", year: 2026, month: 3)
      assert_select "a[aria-label='Next month'][aria-disabled='true']:not([href])"
    end
  end

  def test_selected_month_is_preserved_in_details_csv_and_sync
    filters = { range: "month", year: 2025, month: 12 }
    store_invoice("DEC", issued: "2025-12-30", stored: "2025-12-31T22:59:59Z")
    store_invoice("JAN", issued: "2025-12-31", stored: "2025-12-31T23:00:00Z")
    csv_path = download_csv_invoices_path(filters.merge(format: :csv))
    detail_path = invoice_path("KSEF-DEC", filters)

    assert_no_enqueued_jobs do
      get invoices_path(filters)
      assert_invoice_order "DEC"
      assert_select "a[href=?]", detail_path
      assert_select "a[href=?]", csv_path
      assert_select "form[method=post][action=?]", sync_invoices_path(filters)
      get detail_path
      assert_select "a[href=?]", invoices_path(filters), text: "Back to List"
      get csv_path
      assert_equal [ "Seller DEC" ], CSV.parse(response.body, headers: true)["Seller name"]
    end

    dates = { from_date: "2025-12-01", to_date: "2025-12-31" }
    assert_enqueued_with(job: KsefFetchInvoiceListJob, args: [ @profile.id, dates ]) do
      post sync_invoices_path(filters)
    end
    assert_redirected_to invoices_path(filters), status: :see_other
  end

  def test_custom_range_includes_both_boundary_days_in_list_and_csv
    filters = { range: "custom", from_date: "2026-04-02", to_date: "2026-04-03" }
    store_invoice("BEFORE", issued: "2026-04-01", stored: "2026-04-01T23:59:59+02:00")
    store_invoice("START", issued: "2026-04-01", stored: "2026-04-02T00:00:00+02:00")
    store_invoice("END", issued: "2026-04-02", stored: "2026-04-03T23:59:59+02:00")
    store_invoice("AFTER", issued: "2026-04-02", stored: "2026-04-04T00:00:00+02:00")

    get invoices_path(filters)
    assert_response :success
    assert_invoice_order "END", "START"
    assert_select "input[name=from_date][value=?]", filters[:from_date]
    assert_select "input[name=to_date][value=?]", filters[:to_date]
    csv_path = download_csv_invoices_path(filters.merge(format: :csv))
    assert_select "a[href=?]", csv_path

    get csv_path
    assert_response :success
    assert_equal [ "Seller END", "Seller START" ], CSV.parse(response.body, headers: true)["Seller name"]
  end

  def test_empty_list_and_legacy_refresh_parameter_do_not_trigger_sync
    assert_no_enqueued_jobs do
      get invoices_path(refresh: 1)
      assert_response :success
      assert_select "a[href=?]", download_csv_invoices_path(format: :csv), count: 0

      store_invoice("ARRIVED")
      get invoices_path
      assert_response :success
      assert_invoice_order "ARRIVED"
    end
  end

  def test_sync_progress_and_wait_time_are_local_and_specific_to_the_date_range
    store_invoice("READY").update!(xml: "<Faktura/>", xml_fetched_at: Time.current)
    pending = store_invoice("WAITING")
    pending.update!(next_xml_fetch_at: 61.seconds.from_now)
    store_invoice("OLDER", issued: "2026-03-10")

    assert_no_enqueued_jobs do
      get invoices_path
      assert_includes response.body, "XML ready · 1 of 2"
      assert_includes response.body, "Next attempt after 18.04.2026 12:01:01"
      pending.update!(xml: "<Faktura/>", xml_fetched_at: Time.current, next_xml_fetch_at: nil)
      get invoices_path
      assert_includes response.body, "XML ready · 2 of 2"
      refute_includes response.body, "Next attempt after"
    end
  end

  def test_history_progress_is_local_profile_scoped_and_independent_of_the_list_filter
    store_invoice("OLDER", issued: "2025-03-10").update!(xml_fetched_at: Time.current)
    store_invoice("NEW").update!(next_xml_fetch_at: 5.minutes.from_now)
    [ { host: "other.example" }, { nip: "2222222222" }, { id: "other" } ].each do |change|
      other = Profile.new(**{ id: @profile.id, host: @profile.host, nip: @profile.nip, name: "Other", token: "test" }.merge(change))
      KsefInvoiceSyncRange.record_completion!(other, Date.new(2022, 1, 1), Date.current)
      KsefInvoice.upsert_from_ksef_invoice!({ "ksefNumber" => "OTHER" }, profile: other)
    end
    KsefInvoiceSyncRange.record_completion!(@profile, Date.new(2026, 4, 1), Date.current)
    window = KsefInvoiceSyncRange.next_window(@profile)
    window.update!(retry_at: 10.minutes.from_now)
    assert_no_enqueued_jobs do
      get invoices_path
      assert_response :success
      assert_select "progress[aria-label='History dates checked'][value='17']"
      assert_select "progress[aria-label='Invoice XML downloaded'][value='1'][max='2']"
      assert_select "a[href=?]", invoices_path(range: "custom", from_date: "2022-01-01", to_date: "2026-04-18"), text: "View all dates"
      assert_includes response.body, "API limit · Resuming after 18.04.2026 12:10:00"
      assert_includes response.body, "Next attempt after 18.04.2026 12:05:00"
      window.update!(retry_at: nil, failed_at: Time.current)
      get sync_progress_invoices_path(profile_id: "other")
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_includes response.body, "History sync interrupted"
      assert_includes response.body, "2026-04-01 – 2026-04-17"
      refute_includes response.body, "FV/NEW"
      assert_select "progress[aria-label='History dates checked'][value='17']"
    end
  end

  def test_invalid_ranges_do_not_display_export_or_sync_invoices
    store_invoice("EXISTING")
    [ "2026-04-31", "2026-04-15" ].each do |from|
      filters = { range: "custom", from_date: from, to_date: "2026-04-14" }
      assert_no_enqueued_jobs do
        get invoices_path(filters)
        assert_response :success
        refute_includes response.body, "FV/EXISTING"
        assert_select "a[href*='download_csv']", count: 0

        get download_csv_invoices_path(filters.merge(format: :csv))
        assert_redirected_to invoices_path(filters)

        post sync_invoices_path(filters)
        assert_redirected_to invoices_path(filters)
      end
    end
  end

  def test_download_csv_escapes_formula_like_seller_names
    store_invoice("FIRST", issued: "2026-04-12", seller: "=SUM(1,2)")
    store_invoice("SECOND", issued: "2026-04-11", seller: " \t@SUM(A1:A2)")

    get download_csv_invoices_path(format: :csv)
    assert_response :success
    rows = CSV.parse(response.body, headers: true)
    assert_equal [ "'=SUM(1,2)", "' \t@SUM(A1:A2)" ], rows["Seller name"]
  end

  def test_invoice_summary_is_available_while_xml_is_pending
    invoice = store_invoice("PENDING")

    assert_no_enqueued_jobs do
      get invoice_path(invoice.ksef_number)
      assert_response :success
      assert_includes response.body, invoice.invoice_number
      assert_includes response.body, invoice.seller_name
      assert_select "summary", count: 0
      assert_select "h3", text: "Payment Details", count: 0
      assert_select "a[href=?]", download_invoice_path(invoice.ksef_number), count: 0
      assert_select "button[data-controller='invoice-pdf-download']:not([disabled])", count: 0

      get xml_invoice_path(invoice.ksef_number)
      assert_response :conflict

      get download_invoice_path(invoice.ksef_number)
      assert_response :conflict
    end
  end

  def test_detail_and_both_downloads_use_stored_xml
    invoice = store_invoice("XML")
    xml = <<~XML
      <Faktura xmlns="http://crd.gov.pl/wzor/2025/06/25/13775/">
        <Fa>
          <KodWaluty>PLN</KodWaluty>
          <P_1>2026-04-10</P_1>
          <P_2>FV/XML</P_2>
          <P_13_1>100.00</P_13_1>
          <P_14_1>23.00</P_14_1>
          <P_15>123.00</P_15>
          <FaWiersz><NrWierszaFa>1</NrWierszaFa><P_7>Pozycja XML – Łódź</P_7></FaWiersz>
        </Fa>
      </Faktura>
    XML
    invoice.update!(xml: xml, xml_fetched_at: Time.current)

    assert_no_enqueued_jobs do
      get invoice_path(invoice.ksef_number)
      assert_response :success
      assert_includes response.body, "Pozycja XML – Łódź"
      assert_select "a[href=?]", download_invoice_path(invoice.ksef_number)
      assert_select "button[data-invoice-pdf-download-xml-url-value=?]", xml_invoice_path(invoice.ksef_number)
      assert_select "button[data-invoice-pdf-download-download-name-value=?]", "2026-04-10 - KSEF-XML"

      get xml_invoice_path(invoice.ksef_number)
      assert_response :success
      assert_equal "application/xml", response.media_type
      assert_equal xml, response.body

      get download_invoice_path(invoice.ksef_number)
      assert_response :success
      assert_equal "application/xml", response.media_type
      assert_includes response.headers["Content-Disposition"], "attachment"
      assert_includes response.headers["Content-Disposition"], "KSEF-XML.xml"
      assert_equal xml, response.body
    end
  end

  def test_preview_includes_payments_contacts_dates_and_repeated_fields
    invoice = store_invoice("DETAIL", stored: "2026-04-10T23:00:00Z")
    xml = <<~XML
      <Faktura xmlns="urn:fa">
        <Podmiot1><DaneKontaktowe><Email>seller@example.org</Email><Telefon>123</Telefon></DaneKontaktowe></Podmiot1>
        <Podmiot2><NrKlienta>C-1</NrKlienta></Podmiot2>
        <Podmiot3><DaneIdentyfikacyjne><Nazwa>Shop</Nazwa></DaneIdentyfikacyjne><Adres><AdresL1>Road A</AdresL1></Adres><Rola>2</Rola></Podmiot3>
        <Podmiot3><DaneIdentyfikacyjne><Nazwa>Office</Nazwa></DaneIdentyfikacyjne><Adres><AdresL1>Road B</AdresL1></Adres><Rola>5</Rola></Podmiot3>
        <Fa>
          <P_1M>Gdańsk</P_1M><WZ>WZ-1</WZ><WZ>WZ-2</WZ>
          <OkresFa><P_6_Od>2026-03-01</P_6_Od><P_6_Do>2026-03-31</P_6_Do></OkresFa>
          <DodatkowyOpis><Klucz>Note</Klucz><Wartosc>First</Wartosc></DodatkowyOpis>
          <DodatkowyOpis><NrWiersza>1</NrWiersza><Klucz>Note</Klucz><Wartosc>&lt;script&gt;Second&lt;/script&gt;</Wartosc></DodatkowyOpis>
          <FaWiersz><Indeks>Z-7</Indeks><P_9B>123.00</P_9B><P_11A>123.00</P_11A><P_12>23</P_12></FaWiersz>
          <Platnosc>
            <Zaplacono>1</Zaplacono><DataZaplaty>2026-04-08</DataZaplaty>
            <TerminPlatnosci><Termin>2026-04-15</Termin></TerminPlatnosci>
            <FormaPlatnosci>2</FormaPlatnosci>
            <RachunekBankowy><NrRB>0011</NrRB><SWIFT>TESTPL21</SWIFT></RachunekBankowy>
            <RachunekBankowy><NrRB>0022</NrRB><NazwaBanku>Bank B</NazwaBanku></RachunekBankowy>
          </Platnosc>
          <WarunkiTransakcji>
            <Umowy><NrUmowy>Contract-1</NrUmowy></Umowy>
            <Zamowienia><DataZamowienia>2026-03-03</DataZamowienia><NrZamowienia>Order-1</NrZamowienia></Zamowienia>
          </WarunkiTransakcji>
        </Fa>
        <Stopka><Informacje><StopkaFaktury>Footer A</StopkaFaktury></Informacje></Stopka>
      </Faktura>
    XML
    invoice.update!(xml: xml, buyer_name: "Buyer", raw_metadata: { "invoicingMode" => "Offline" })
    get invoice_path(invoice.ksef_number)
    assert_response :success
    assert_select "dd", text: "2026-04-11"
    assert_select "dd", text: "2026-03-01 – 2026-03-31"
    assert_select "dd", text: "Gdańsk"
    assert_select "p", text: "seller@example.org · 123"
    assert_select "p", text: "Customer number C-1"
    assert_select "tbody" do
      assert_select "td", text: /123.00 gross/
      assert_select "td", text: /Index Z-7/
      assert_select "td", text: "100.00*"
      assert_select "td", text: "23.00*"
    end
    [ "Paid", "2026-04-08", "2026-04-15", "Credit / Debit Card", "TESTPL21", "Bank B" ].each do |value|
      assert_select "dd", text: value
    end
    assert_select "button[data-clipboard-text-value='0011']"
    assert_select "button[data-clipboard-text-value='0022']"
    assert_select "details:not([open])", count: 2
    [ "First", "Shop · Road A", "Office · Road B", "WZ-1", "WZ-2", "Contract-1",
      "Order-1 · 2026-03-03", "Footer A", "Offline" ].each do |value|
      assert_select "details dd", text: value
    end
    assert_select "details dt", text: "Note · line 1"
    assert_select "details script", count: 0
    assert_includes response.body, "&lt;script&gt;Second&lt;/script&gt;"
  end

  def test_list_marks_only_corrections_in_both_layouts_before_xml_is_available
    store_invoice("NORMAL")
    %w[Kor KOR_ZAL KorRoz].each { |type| store_invoice(type).update!(invoice_type: type) }

    get invoices_path
    assert_response :success
    assert_select "tbody span", text: "Correction", count: 3
    assert_select "span", text: "Correction", count: 6
    assert_select "a[href=?] span", invoice_path("KSEF-NORMAL"), text: "Correction", count: 0
    assert_select "a[href=?] span", invoice_path("KSEF-Kor"), text: "Correction", count: 2
  end

  def test_correction_pairs_lines_and_links_only_to_originals_in_this_profile
    store_invoice("LOCAL", issued: "2026-01-01")
    store_invoice("OTHER").update!(profile_id: "another-profile")
    invoice = store_invoice("CORRECTION")
    xml = <<~XML
      <Faktura><Fa>
        <RodzajFaktury>KOR</RodzajFaktury><PrzyczynaKorekty>Return</PrzyczynaKorekty>
        <DaneFaKorygowanej><NrFaKorygowanej>FV/LOCAL</NrFaKorygowanej><DataWystFaKorygowanej>2026-01-01</DataWystFaKorygowanej><NrKSeFFaKorygowanej>KSEF-LOCAL</NrKSeFFaKorygowanej></DaneFaKorygowanej>
        <DaneFaKorygowanej><NrFaKorygowanej>FV/OTHER</NrFaKorygowanej><NrKSeFFaKorygowanej>KSEF-OTHER</NrKSeFFaKorygowanej></DaneFaKorygowanej>
        <FaWiersz><UU_ID>a</UU_ID><P_11>100.00</P_11><P_12>23</P_12><StanPrzed>1</StanPrzed></FaWiersz>
        <FaWiersz><UU_ID>a</UU_ID><P_11>40.00</P_11><P_12>23</P_12></FaWiersz>
      </Fa></Faktura>
    XML
    invoice.update!(invoice_type: "Kor", xml: xml, gross_amount: "-73.80", net_amount: "-60.00", vat_amount: "-13.80")
    get invoice_path(invoice.ksef_number, range: "last_month")
    assert_response :success
    assert_select "h3", text: "Correction invoice"
    assert_select "p", text: /Return/
    assert_select "a[href=?]", invoice_path("KSEF-LOCAL", range: "last_month"), text: "FV/LOCAL"
    assert_select "a[href=?]", invoice_path("KSEF-LOCAL", range: "last_month"), text: "KSEF-LOCAL"
    assert_select "a[href*='KSEF-OTHER']", count: 0
    assert_select "a", text: "KSEF-OTHER", count: 0
    assert_includes response.body, "KSEF-OTHER"
    assert_includes response.body, "not synced locally"
    assert_includes response.body, "FV/OTHER"
    assert_select "tbody tr", count: 3
    assert_select "tbody tr:first-child", text: /Before correction/
    assert_select "tbody tr:nth-child(2)", text: /After correction/
    assert_select "tbody tr:last-child", text: /Difference.*-60\.00.*-13\.80.*-73\.80/m
    assert_select "tfoot", text: /Correction total/

    get css_select("a").find { |a| a.text == "KSEF-LOCAL" }["href"]
    assert_response :success
    assert_select "h2", text: "FV/LOCAL"
    assert_select "a[href=?]", invoices_path(range: "last_month"), text: "Back to List"
  end

  def test_sync_posts_the_selected_dates_for_the_signed_in_profile
    dates = { from_date: "2026-02-01", to_date: "2026-02-15" }
    filters = dates.merge(range: "custom")
    get invoices_path(filters)
    assert_select "form[method=post][action=?]", sync_invoices_path(filters)

    assert_enqueued_with(job: KsefFetchInvoiceListJob, args: [ @profile.id, dates ]) do
      post sync_invoices_path(filters), params: { profile_id: "another-profile" }
    end
    assert_redirected_to invoices_path(filters), status: :see_other
  end

  def test_sync_resolves_presets_and_keeps_the_selected_range
    dates = { from_date: "2026-03-01", to_date: "2026-03-31" }
    assert_enqueued_with(job: KsefFetchInvoiceListJob, args: [ @profile.id, dates ]) do
      post sync_invoices_path(range: "last_month")
    end
    assert_redirected_to invoices_path(range: "last_month"), status: :see_other
  end

  def test_sync_reports_a_queue_failure_and_keeps_the_filter
    KsefFetchInvoiceListJob.stub(:perform_later, ->(*) { raise SolidQueue::Job::EnqueueError }) do
      post sync_invoices_path(range: "last_month")
    end
    assert_redirected_to invoices_path(range: "last_month"), status: :see_other
    assert_match(/Could not queue/, flash[:alert])
  end

  private

  def store_invoice(id, issued: "2026-04-10", stored: nil, seller: "Seller #{id}")
    KsefInvoice.upsert_from_ksef_invoice!({
      "ksefNumber" => "KSEF-#{id}",
      "invoiceNumber" => "FV/#{id}",
      "issueDate" => issued,
      "permanentStorageDate" => stored,
      "invoiceType" => "VAT",
      "seller" => { "name" => seller, "nip" => "1234567890" },
      "currency" => "PLN",
      "netAmount" => "100.00",
      "vatAmount" => "23.00",
      "grossAmount" => "123.00"
    }.compact, profile: @profile)
  end

  def assert_invoice_order(*ids)
    paths = css_select("a[href]").map { |link| link["href"].split("?").first }.uniq
    assert_equal ids.map { |id| invoice_path("KSEF-#{id}") }, paths.grep(%r{/invoices/KSEF-})
  end
end
