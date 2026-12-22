# frozen_string_literal: true

require "test_helper"

class KsefInvoiceTest < ActiveSupport::TestCase
  def setup
    super
    @profile = Ksef::Models::Profile.new(
      id: "hento-testowe",
      name: "HENTO (testowe)",
      nip: "111-111-11-11",
      token: "seed-token",
      host: "api-test.example"
    )
  end

  def test_upsert_from_ksef_invoice_creates_local_invoice_summary
    invoice = Ksef::Models::Invoice.new(
      "ksefNumber" => "KSEF-1",
      "invoiceNumber" => "FV/1/2026",
      "issueDate" => "2026-06-13",
      "invoiceType" => "VAT",
      "seller" => { "name" => "Seller", "nip" => "1234567890" },
      "buyer" => { "name" => "Buyer", "nip" => "9876543210" },
      "currency" => "PLN",
      "netAmount" => "100.00",
      "grossAmount" => "123.00",
      "vatAmount" => "23.00"
    )

    record = KsefInvoice.upsert_from_ksef_invoice!(invoice, profile: @profile)

    assert_predicate record, :persisted?
    assert_equal "1111111111", record.nip
    assert_equal "KSEF-1", record.ksef_number
    assert_equal "FV/1/2026", record.invoice_number
    assert_equal Date.new(2026, 6, 13), record.issue_date
    assert_equal "Seller", record.seller_name
    assert_nil record.xml_fetched_at
    assert_equal "KSEF-1", record.raw_metadata["ksefNumber"]
  end

  def test_upsert_updates_existing_invoice_without_clearing_xml
    existing = KsefInvoice.create!(
      profile_id: @profile.id,
      profile_name: @profile.name,
      host: @profile.host,
      nip: "1111111111",
      ksef_number: "KSEF-1",
      invoice_number: "old",
      xml: "<Invoice/>",
      xml_fetched_at: Time.current
    )

    KsefInvoice.upsert_from_ksef_invoice!(
      Ksef::Models::Invoice.new("ksefNumber" => "KSEF-1", "invoiceNumber" => "new"),
      profile: @profile
    )

    existing.reload
    assert_equal "new", existing.invoice_number
    assert_equal "<Invoice/>", existing.xml
    assert_not_nil existing.xml_fetched_at
  end

  def test_mark_xml_fetched_stores_xml_and_resets_retry_state
    record = KsefInvoice.create!(
      profile_id: @profile.id,
      profile_name: @profile.name,
      host: @profile.host,
      nip: "1111111111",
      ksef_number: "KSEF-1",
      xml_fetch_attempts: 2,
      next_xml_fetch_at: 1.hour.from_now,
      last_sync_error: "old error"
    )

    record.mark_xml_fetched!(
      Ksef::Models::Invoice.new(
        "ksefNumber" => "KSEF-1",
        "invoiceNumber" => "FV/XML",
        "xml" => "<Invoice>ok</Invoice>"
      )
    )

    record.reload
    assert_equal "<Invoice>ok</Invoice>", record.xml
    assert_equal "FV/XML", record.invoice_number
    assert_not_nil record.xml_fetched_at
    assert_nil record.next_xml_fetch_at
    assert_equal 0, record.xml_fetch_attempts
    assert_nil record.last_sync_error
    refute record.raw_metadata.key?("xml")
  end
end
