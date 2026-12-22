# frozen_string_literal: true

require "test_helper"
class InvoiceXmlMapperTest < ActiveSupport::TestCase
  def test_call_maps_polish_schema_xml
    xml = <<~XML
      <fa:Faktura xmlns:fa="http://crd.gov.pl/wzor/2025/06/25/13775/">
        <fa:Podmiot1>
          <fa:DaneIdentyfikacyjne>
            <fa:NIP>1234567890</fa:NIP>
            <fa:Nazwa>Seller Sp. z o.o.</fa:Nazwa>
          </fa:DaneIdentyfikacyjne>
          <fa:Adres>
            <fa:KodKraju>PL</fa:KodKraju>
            <fa:Ulica>Sprzedazowa</fa:Ulica>
            <fa:NrDomu>3</fa:NrDomu>
            <fa:KodPocztowy>00-001</fa:KodPocztowy>
            <fa:Miejscowosc>Warszawa</fa:Miejscowosc>
          </fa:Adres>
        </fa:Podmiot1>
        <fa:Podmiot2>
          <fa:DaneIdentyfikacyjne>
            <fa:NIP>9876543210</fa:NIP>
            <fa:Nazwa>Buyer SA</fa:Nazwa>
          </fa:DaneIdentyfikacyjne>
          <fa:Adres>
            <fa:KodKraju>PL</fa:KodKraju>
            <fa:Ulica>Kupiecka</fa:Ulica>
            <fa:NrDomu>8</fa:NrDomu>
            <fa:KodPocztowy>00-002</fa:KodPocztowy>
            <fa:Miejscowosc>Warszawa</fa:Miejscowosc>
          </fa:Adres>
        </fa:Podmiot2>
        <fa:Fa>
          <fa:RodzajFaktury>VAT</fa:RodzajFaktury>
          <fa:KodWaluty>PLN</fa:KodWaluty>
          <fa:P_1>2026-02-11</fa:P_1>
          <fa:P_2>FV/9/2026</fa:P_2>
          <fa:P_6>2026-02-10</fa:P_6>
          <fa:P_13_1>100.00</fa:P_13_1>
          <fa:P_13_2>50.00</fa:P_13_2>
          <fa:P_14_1>23.00</fa:P_14_1>
          <fa:P_14_2>11.50</fa:P_14_2>
          <fa:P_15>184.50</fa:P_15>
        </fa:Fa>
        <fa:FaWiersz>
          <fa:NrWierszaFa>1</fa:NrWierszaFa>
          <fa:P_7>Usluga testowa</fa:P_7>
          <fa:P_8A>szt</fa:P_8A>
          <fa:P_8B>2</fa:P_8B>
          <fa:P_9A>50.00</fa:P_9A>
          <fa:P_11>100.00</fa:P_11>
          <fa:P_12>23</fa:P_12>
          <fa:P_11Vat>23.00</fa:P_11Vat>
          <fa:P_11A>123.00</fa:P_11A>
        </fa:FaWiersz>
      </fa:Faktura>
    XML

    mapper = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-123")
    result = mapper.call(xml)

    assert_equal "KSEF-123", result["ksefNumber"]
    assert_equal "FV/9/2026", result["invoiceNumber"]
    assert_equal "VAT", result["invoiceType"]
    assert_equal "2026-02-11", result["issueDate"]
    assert_equal "2026-02-10", result["invoicingDate"]
    assert_equal "150.00", result["netAmount"]
    assert_equal "34.50", result["vatAmount"]
    assert_equal "184.50", result["grossAmount"]
    assert_equal "PLN", result["currency"]
    assert_equal "Seller Sp. z o.o.", result.dig("seller", "name")
    assert_equal "Sprzedazowa 3, 00-001 Warszawa, PL", result.dig("seller", "address")
    assert_equal "Buyer SA", result.dig("buyer", "name")
    assert_equal "Kupiecka 8, 00-002 Warszawa, PL", result.dig("buyer", "address")
    assert_equal "Usluga testowa", result["items"].first["description"]
    assert_equal xml, result["xml"]
  end

  def test_fa3_combines_standard_and_zero_rate_sales_and_maps_payment_and_address_lines
    xml = <<~XML
      <Faktura xmlns="http://crd.gov.pl/wzor/2025/06/25/13775/">
        <Podmiot1>
          <Adres><KodKraju>PL</KodKraju><AdresL1>ul. Łąkowa 3</AdresL1><AdresL2>90-001 Łódź</AdresL2></Adres>
        </Podmiot1>
        <Podmiot2>
          <Adres><KodKraju>PL</KodKraju><AdresL1>ul. Polna 4, 00-001 Warszawa</AdresL1></Adres>
        </Podmiot2>
        <Fa>
          <KodWaluty>PLN</KodWaluty>
          <P_13_1>100.00</P_13_1>
          <P_14_1>23.00</P_14_1>
          <P_13_6_1>50.00</P_13_6_1>
          <P_15>173.00</P_15>
          <Adnotacje><P_18A>2</P_18A></Adnotacje>
          <FaWiersz><NrWierszaFa>1</NrWierszaFa><P_11>100.00</P_11><P_12>23</P_12></FaWiersz>
          <FaWiersz><NrWierszaFa>2</NrWierszaFa><P_11>50.00</P_11><P_12>0 KR</P_12></FaWiersz>
          <Platnosc>
            <TerminPlatnosci><Termin>2026-03-20</Termin></TerminPlatnosci>
            <FormaPlatnosci>6</FormaPlatnosci>
          </Platnosc>
        </Fa>
      </Faktura>
    XML

    result = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-MIXED").call(xml)

    assert_equal "150.00", result["netAmount"]
    assert_equal "23.00", result["vatAmount"]
    assert_equal "173.00", result["grossAmount"]
    assert_equal "ul. Łąkowa 3, 90-001 Łódź, PL", result.dig("seller", "address")
    assert_equal "ul. Polna 4, 00-001 Warszawa, PL", result.dig("buyer", "address")
    assert_equal "2026-03-20", result["paymentDueDate"]
    assert_equal "6", result["paymentMethod"]
    assert_equal xml, result["xml"]
  end

  def test_prefixed_fa3_uses_only_invoice_currency_summary_fields_and_supports_custom_payment
    xml = <<~XML
      <fa:Faktura xmlns:fa="http://crd.gov.pl/wzor/2025/06/25/13775/">
        <fa:Fa>
          <fa:KodWaluty>EUR</fa:KodWaluty>
          <fa:P_13_1>-100.00</fa:P_13_1>
          <fa:P_14_1>-23.00</fa:P_14_1>
          <fa:P_14_1W>-98.21</fa:P_14_1W>
          <fa:P_13_6_2>-12.34</fa:P_13_6_2>
          <fa:P_13_6_3>-37.66</fa:P_13_6_3>
          <fa:P_15>-173.00</fa:P_15>
          <fa:Adnotacje><fa:P_18A>1</fa:P_18A></fa:Adnotacje>
          <fa:RodzajFaktury>KOR</fa:RodzajFaktury>
          <fa:Platnosc>
            <fa:PlatnoscInna>1</fa:PlatnoscInna>
            <fa:OpisPlatnosci>Kompensata</fa:OpisPlatnosci>
          </fa:Platnosc>
        </fa:Fa>
        <fa:Zalacznik><fa:P_13_1>500</fa:P_13_1><fa:P_14_1>115</fa:P_14_1></fa:Zalacznik>
      </fa:Faktura>
    XML

    result = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-CORRECTION").call(xml)

    assert_equal "-150.00", result["netAmount"]
    assert_equal "-23.00", result["vatAmount"]
    assert_equal "EUR", result["currency"]
    assert_nil result["paymentDueDate"]
    assert_equal "Kompensata", result["paymentMethod"]
  end

  def test_summary_does_not_lose_cents_on_large_values
    xml = "<Faktura><Fa><P_13_1>1234567890123456.00</P_13_1><P_13_7>0.01</P_13_7></Fa></Faktura>"
    result = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-LARGE").call(xml)

    assert_equal "1234567890123456.01", result["netAmount"]
  end

  def test_ubl_summary_addresses_and_payments
    xml = <<~XML
      <Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"
        xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2"
        xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2">
        <cac:AccountingSupplierParty><cac:Party><cac:PostalAddress>
          <cbc:StreetName>Main St</cbc:StreetName><cbc:BuildingNumber>2</cbc:BuildingNumber>
          <cbc:CityName>Berlin</cbc:CityName><cbc:PostalZone>10115</cbc:PostalZone>
          <cac:Country><cbc:IdentificationCode>DE</cbc:IdentificationCode></cac:Country>
        </cac:PostalAddress></cac:Party></cac:AccountingSupplierParty>
        <cac:PaymentMeans>
          <cbc:PaymentMeansCode>30</cbc:PaymentMeansCode><cbc:PaymentDueDate>2026-04-04</cbc:PaymentDueDate>
        </cac:PaymentMeans>
        <cac:TaxTotal><cbc:TaxAmount currencyID="EUR">19.00</cbc:TaxAmount></cac:TaxTotal>
        <cac:LegalMonetaryTotal>
          <cbc:TaxExclusiveAmount currencyID="EUR">100.00</cbc:TaxExclusiveAmount>
          <cbc:TaxInclusiveAmount currencyID="EUR">119.00</cbc:TaxInclusiveAmount>
        </cac:LegalMonetaryTotal>
      </Invoice>
    XML

    result = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-UBL").call(xml)

    assert_equal "100.00", result["netAmount"]
    assert_equal "19.00", result["vatAmount"]
    assert_equal "119.00", result["grossAmount"]
    assert_equal "EUR", result["currency"]
    assert_equal "Main St 2, 10115 Berlin, DE", result.dig("seller", "address")
    assert_equal "2026-04-04", result["paymentDueDate"]
    assert_equal "30", result["paymentMethod"]
  end

  def test_call_raises_on_invalid_xml
    mapper = Ksef::Services::InvoiceXmlMapper.new(ksef_number: "KSEF-123")

    error = assert_raises(Ksef::InvoiceError) { mapper.call("<Invoice>") }
    assert_match(/Invalid invoice XML/, error.message)
  end
end
