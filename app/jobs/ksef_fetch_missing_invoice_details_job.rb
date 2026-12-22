# frozen_string_literal: true

class KsefFetchMissingInvoiceDetailsJob < KsefInvoiceSyncJob
  # Bounds memory use. Available API quota determines when the work pauses.
  BATCH_SIZE = 100

  # Older Solid Queue entries include a second argument with the old batch size.
  def perform(profile_id, _legacy_limit = nil)
    profile = Profile.find(profile_id)
    invoices = KsefInvoice.for_profile(profile).due_for_xml_fetch.limit(BATCH_SIZE).to_a
    return if invoices.empty?

    client = authenticated_client(profile, group: "invoiceDownload")

    invoices.each do |invoice_record|
      fetch_invoice_xml!(invoice_record, client)
    rescue Ksef::InvoiceError => e
      invoice_record.mark_xml_fetch_failed!(e)
    end

    self.class.perform_later(profile_id) if KsefInvoice.for_profile(profile).due_for_xml_fetch.exists?
  rescue Ksef::ApiRateLimiter::LimitExceeded => e
    retry_at = e.retry_at + RATE_LIMIT_RETRY_BUFFER
    KsefInvoice.for_profile(profile).due_for_xml_fetch.update_all(next_xml_fetch_at: retry_at)
    self.class.set(wait_until: retry_at).perform_later(profile_id)
  end

  private

  def fetch_invoice_xml!(invoice_record, client)
    return if invoice_record.xml_fetched_at.present?

    invoice = Ksef::Models::Invoice.find(ksef_number: invoice_record.ksef_number, client: client)
    invoice_record.mark_xml_fetched!(invoice)
  end
end
