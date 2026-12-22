# frozen_string_literal: true

class KsefInvoiceHistoryJob < KsefInvoiceSyncJob
  def perform(profile_id)
    profile = Profile.find(profile_id)
    window = KsefInvoiceSyncRange.next_window(profile)
    return if !window || window.retry_at&.future?

    window.update!(retry_at: nil, failed_at: nil)
    client = authenticated_client(profile, group: "invoiceMetadata", history: true)
    loop do
      filter = Invoices::DateFilter.new({ from_date: window.from_date, to_date: window.to_date })
      fetch_pages(client, profile, filter.query_params, window.page_offset, window.cursor) do |page|
        window.update!(page_offset: page.next_offset, cursor: page.next_cursor) if page.next_offset
      end
      KsefInvoiceSyncRange.record_completion!(profile, window.from_date, window.to_date)
      window = KsefInvoiceSyncRange.next_window(profile)
      break unless window

      window.save!
    end
    enqueue_detail_sync_if_needed(profile)
  rescue Ksef::ApiRateLimiter::LimitExceeded => e
    window.update!(retry_at: e.retry_at + RATE_LIMIT_RETRY_BUFFER)
    enqueue_detail_sync_if_needed(profile)
    self.class.set(wait_until: window.retry_at).perform_later(profile.id)
  rescue StandardError
    # Keep the checkpoint for the next scheduler tick. Never display raw API errors.
    window&.update!(failed_at: Time.current) if window&.persisted?
    raise
  end
end
