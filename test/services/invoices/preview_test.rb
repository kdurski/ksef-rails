# frozen_string_literal: true

require "test_helper"

class Invoices::PreviewTest < ActiveSupport::TestCase
  def test_line_amounts_use_decimal_rounding_and_preserve_explicit_amounts
    gross = Invoices::LineItem.new("grossAmount" => "0.03", "vatRate" => "23")
    assert_equal BigDecimal("0.01"), gross.amounts["vatAmount"]
    assert_equal BigDecimal("0.02"), gross.amounts["netAmount"]
    assert gross.calculated?("netAmount")
    refute gross.calculated?("grossAmount")

    negative = Invoices::LineItem.new("netAmount" => "-0.50", "vatRate" => "23")
    assert_equal BigDecimal("-0.12"), negative.amounts["vatAmount"]
    assert_equal BigDecimal("-0.62"), negative.amounts["grossAmount"]

    explicit = Invoices::LineItem.new("netAmount" => "0.50", "grossAmount" => "0.61", "vatRate" => "23")
    assert_equal BigDecimal("0.11"), explicit.amounts["vatAmount"]
    assert explicit.calculated?("vatAmount")

    zero = Invoices::LineItem.new("netAmount" => "1.00", "vatRate" => "0 KR")
    assert_equal 0, zero.amounts["vatAmount"]
    assert_equal 1, zero.amounts["grossAmount"]
  end

  def test_does_not_invent_rates_or_amounts
    [ nil, "zw", "np I", "?", "-100" ].each do |rate|
      line = Invoices::LineItem.new("netAmount" => "10", "vatRate" => rate)
      assert_nil line.amounts["grossAmount"]
      assert_nil line.amounts["vatAmount"]
    end
  end

  def test_prefixed_xml_uses_payment_description_and_reports_partial_payment
    invoice = KsefInvoice.new(xml: <<~XML)
      <f:Faktura xmlns:f="urn:test"><f:Fa>
        <f:Platnosc>
          <f:ZnacznikZaplatyCzesciowej>1</f:ZnacznikZaplatyCzesciowej>
          <f:TerminPlatnosci><f:Termin>2026-03-20</f:Termin></f:TerminPlatnosci>
          <f:TerminPlatnosci><f:Termin>2026-04-20</f:Termin></f:TerminPlatnosci>
          <f:OpisPlatnosci>Kompensata</f:OpisPlatnosci>
        </f:Platnosc>
      </f:Fa></f:Faktura>
    XML
    preview = Invoices::Preview.new(invoice)
    assert_equal "Partially paid", preview.payment_status
    assert_equal "Kompensata", preview.payments["Payment method"]
    assert_equal "2026-03-20, 2026-04-20", preview.payments["Payment deadline"]
  end

  def test_ambiguous_pairs_are_left_in_document_order
    invoice = KsefInvoice.new(invoice_type: "Kor", xml: <<~XML)
      <Faktura><Fa>
        <FaWiersz><NrWierszaFa>1</NrWierszaFa><P_7>A</P_7><StanPrzed>1</StanPrzed></FaWiersz>
        <FaWiersz><NrWierszaFa>2</NrWierszaFa><P_7>B</P_7></FaWiersz>
        <FaWiersz><NrWierszaFa>1</NrWierszaFa><P_7>C</P_7></FaWiersz>
        <FaWiersz><NrWierszaFa>1</NrWierszaFa><P_7>D</P_7></FaWiersz>
      </Fa></Faktura>
    XML
    preview = Invoices::Preview.new(invoice)
    assert_equal preview.lines.map { |line| [ line ] }, preview.line_groups
  end
end
