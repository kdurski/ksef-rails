# frozen_string_literal: true

require "application_system_test_case"

class InvoicesPdfDownloadTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  def setup
    super
    @config_path = File.join(Dir.tmpdir, "invoices_pdf_download_test_#{Process.pid}_#{object_id}.yml")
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

    data = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-XML-1").call(invoice_xml)
    @invoice = KsefInvoice.upsert_from_ksef_invoice!(data.except("xml", "items"), profile: Profile.find("hento-testowe"))
    @invoice.mark_xml_fetched!(data)
  end

  def teardown
    KsefInvoiceSyncRange.for_profile(Profile.find("hento-testowe")).delete_all
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    @invoice&.destroy!
    @login_request&.destroy!
    super
  end

  def test_download_generates_a_pdf_from_the_stored_xml_and_loads_the_bundle_on_demand
    login_and_finalize_session!
    visit invoices_path(range: "custom", from_date: "2026-02-01", to_date: "2026-02-28")
    click_link "XML/1"

    assert_text "Invoice Details"
    assert_text "Pozycja XML"
    assert_selector "tfoot", text: "150.00 23.00 173.00 PLN"
    assert_text "Sprzedazowa 7, 00-010 Warszawa"
    assert_text "ul. Łąkowa 3, 90-001 Łódź"
    assert_text "2026-02-20"
    assert_text "Payment method Bank transfer", normalize_ws: true
    assert_text "Payment status at issue Unknown", normalize_ws: true
    assert_text "0 KR"
    assert_text "123.00*"
    page.execute_script(<<~JS)
      Object.defineProperty(navigator, "clipboard", {
        configurable: true, value: { writeText: async value => { window.copiedText = value } }
      })
    JS
    find('button[aria-label="Copy KSeF ID"]').click
    assert_selector 'button[aria-label="Copy KSeF ID"]', text: "Copied"
    assert_equal "KSEF-XML-1", page.evaluate_script("window.copiedText")
    find('button[aria-label="Copy bank account"]').click
    assert_selector 'button[aria-label="Copy bank account"]', text: "Copied"
    assert_equal "00112233", page.evaluate_script("window.copiedText")
    find("summary", text: "Additional Information").click
    assert_text "Order reference"
    refute pdf_bundle_requested?, "expected the PDF bundle to stay unloaded before clicking the button"

    Dir.mktmpdir("invoice-pdf") do |directory|
      page.driver.browser.download_path = directory
      pdf_path = File.join(directory, "2026-02-11 - KSEF-XML-1.pdf")
      page.execute_script("window.alert = message => { window.__lastAlert = message }")

      click_button "Download PDF"

      Selenium::WebDriver::Wait.new(timeout: 20, message: "Expected a PDF download").until do
        File.file?(pdf_path) || page.evaluate_script("window.__lastAlert")
      end
      assert_nil page.evaluate_script("window.__lastAlert")
      assert_equal "%PDF-", File.binread(pdf_path, 5)
      assert_button "Download PDF", disabled: false
      assert pdf_bundle_requested?, "expected the PDF bundle to load after clicking the button"
    end
  end

  def test_dashboard_chart_opens_a_month_and_preserves_it_on_the_way_to_the_invoice_list
    travel_to Time.zone.local(2026, 4, 18, 12)
    login_and_finalize_session!
    assert_text "No local invoices for this month"
    find("a[aria-label^='February 2026']").click
    assert_text "February 2026"
    assert_text "173.00 PLN"
    click_link "XML/1"
    assert_text "Invoice Details"
    click_link "Back to List"
    assert_current_path invoices_path(range: "month", year: 2026, month: 2)
    assert_text "XML/1"
  end

  def test_month_picker_switches_years_and_keeps_the_selection
    travel_to Time.zone.local(2026, 4, 18, 12)
    login_and_finalize_session!
    visit invoices_path
    find('[data-invoice-date-filter-target="trigger"]').click
    assert_selector 'button[name="month"][aria-pressed="true"]', text: "Apr"
    assert_selector 'button[name="month"][disabled]', count: 8
    select "2025", from: "year"
    assert_no_selector 'button[name="month"][disabled]'
    assert_no_selector 'button[name="month"][aria-pressed="true"]'
    click_button "Dec", exact: true
    assert_text "December 2025"
    assert_no_text "XML/1"

    find('[data-invoice-date-filter-target="trigger"]').click
    assert_select "year", selected: "2025"
    select "2026", from: "year"
    click_button "Feb", exact: true
    assert_text "February 2026"
    assert_text "XML/1"
    find('[data-invoice-date-filter-target="trigger"]').click
    assert_selector 'button[name="month"][aria-pressed="true"]', text: "Feb"
    assert_field "From", with: "2026-02-01"
    assert_field "To", with: "2026-02-28"
  end

  def test_month_arrows_navigate_without_opening_the_filter
    travel_to Time.zone.local(2026, 2, 18, 12)
    login_and_finalize_session!
    visit invoices_path
    assert_text "XML/1"
    assert_selector '[aria-label="Next month"][aria-disabled="true"]:not([href])'

    click_link "Previous month"
    assert_text "January 2026"
    assert_no_text "XML/1"
    click_link "Previous month"
    assert_text "December 2025"
    assert_no_selector '[data-invoice-date-filter-target="panel"]'
    click_link "Next month"
    assert_text "January 2026"
    click_link "Next month"
    assert_text "February 2026 to date"
    assert_text "XML/1"
    assert_no_selector '[data-invoice-date-filter-target="panel"]'
  end

  def test_sync_of_selected_dates_queues_a_job_and_leaves_existing_invoices_visible
    login_and_finalize_session!
    dates = { from_date: "2026-02-01", to_date: "2026-02-28" }
    visit invoices_path(range: "custom", **dates)
    assert_text "XML/1"

    assert_enqueued_with(job: KsefFetchInvoiceListJob, args: [ "hento-testowe", dates ]) do
      accept_confirm(/2026-02-01 to 2026-02-28/) { click_button "Sync selected dates" }
      assert_text "Sync queued"
    end
    assert_text "XML/1"
  end

  def test_history_progress_refreshes_without_changing_the_selected_dates
    login_and_finalize_session!
    profile = Profile.find("hento-testowe")
    KsefInvoiceSyncRange.next_window(profile).save!
    visit invoices_path(range: "custom", from_date: "2026-02-01", to_date: "2026-02-28")
    assert_text "Checking"
    assert_text "XML/1"
    KsefInvoiceSyncRange.record_completion!(profile, KsefInvoiceSyncRange::HISTORY_START, Date.current)
    assert_text "Dates checked · 100%", wait: 10
    assert_text "XML/1"
    assert_current_path invoices_path(range: "custom", from_date: "2026-02-01", to_date: "2026-02-28")
    click_link "View all dates"
    assert_text "XML/1"
    assert_current_path invoices_path(range: "custom", from_date: "2022-01-01", to_date: Date.current.iso8601)
  end

  private

  def login_and_finalize_session!
    visit new_session_path
    click_on "HENTO (testowe)"
    assert_text "Authorizing with KSeF"

    @login_request = KsefLoginRequest.find(current_url[%r{/sessions/(\d+)}, 1])
    @login_request.complete_success!(
      access_token: "session-token",
      refresh_token: "refresh-token",
      valid_until: 1.hour.from_now.iso8601,
      refresh_token_valid_until: 1.day.from_now.iso8601
    )

    assert_text "Logged in successfully to KSeF", wait: 10
  end

  def pdf_bundle_requested?
    page.evaluate_script(<<~JS)
      performance.getEntriesByType("resource").some((entry) => entry.name.includes("ksef_pdf_generator"))
    JS
  end

  def invoice_xml
    <<~XML
      <Faktura xmlns="http://crd.gov.pl/wzor/2025/06/25/13775/">
        <Naglowek>
          <KodFormularza kodSystemowy="FA (3)" wersjaSchemy="1-0E">FA</KodFormularza>
          <WariantFormularza>3</WariantFormularza>
          <DataWytworzeniaFa>2026-02-11T10:00:00Z</DataWytworzeniaFa>
        </Naglowek>
        <Podmiot1>
          <DaneIdentyfikacyjne>
            <NIP>1234567890</NIP>
            <Nazwa>XML Seller</Nazwa>
          </DaneIdentyfikacyjne>
          <Adres>
            <KodKraju>PL</KodKraju>
            <AdresL1>Sprzedazowa 7, 00-010 Warszawa</AdresL1>
          </Adres>
        </Podmiot1>
        <Podmiot2>
          <DaneIdentyfikacyjne>
            <NIP>1111111111</NIP>
            <Nazwa>XML Buyer</Nazwa>
          </DaneIdentyfikacyjne>
          <Adres>
            <KodKraju>PL</KodKraju>
            <AdresL1>ul. Łąkowa 3</AdresL1>
            <AdresL2>90-001 Łódź</AdresL2>
          </Adres>
          <JST>2</JST>
          <GV>2</GV>
        </Podmiot2>
        <Fa>
          <KodWaluty>PLN</KodWaluty>
          <P_1>2026-02-11</P_1>
          <P_2>XML/1</P_2>
          <P_6>2026-02-10</P_6>
          <P_13_1>100.00</P_13_1>
          <P_14_1>23.00</P_14_1>
          <P_13_6_1>50.00</P_13_6_1>
          <P_15>173.00</P_15>
          <Adnotacje>
            <P_16>2</P_16>
            <P_17>2</P_17>
            <P_18>2</P_18>
            <P_18A>2</P_18A>
            <Zwolnienie><P_19N>1</P_19N></Zwolnienie>
            <NoweSrodkiTransportu><P_22N>1</P_22N></NoweSrodkiTransportu>
            <P_23>2</P_23>
            <PMarzy><P_PMarzyN>1</P_PMarzyN></PMarzy>
          </Adnotacje>
          <RodzajFaktury>VAT</RodzajFaktury>
          <DodatkowyOpis><Klucz>Order reference</Klucz><Wartosc>ABC</Wartosc></DodatkowyOpis>
          <FaWiersz>
            <NrWierszaFa>1</NrWierszaFa>
            <P_7>Pozycja XML</P_7>
            <P_8A>szt</P_8A>
            <P_8B>1</P_8B>
            <P_9A>100.00</P_9A>
            <P_11>100.00</P_11>
            <P_12>23</P_12>
          </FaWiersz>
          <FaWiersz>
            <NrWierszaFa>2</NrWierszaFa>
            <P_7>Pozycja ze stawką 0%</P_7>
            <P_8A>szt</P_8A>
            <P_8B>1</P_8B>
            <P_9A>50.00</P_9A>
            <P_11>50.00</P_11>
            <P_12>0 KR</P_12>
          </FaWiersz>
          <Platnosc>
            <TerminPlatnosci><Termin>2026-02-20</Termin></TerminPlatnosci>
            <FormaPlatnosci>6</FormaPlatnosci>
            <RachunekBankowy><NrRB>00112233</NrRB><NazwaBanku>Test Bank</NazwaBanku></RachunekBankowy>
          </Platnosc>
        </Fa>
      </Faktura>
    XML
  end
end
