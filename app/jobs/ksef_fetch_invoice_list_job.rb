# frozen_string_literal: true

class KsefFetchInvoiceListJob < KsefInvoiceSyncJob
  def perform(profile_id, from_date: nil, to_date: nil, page_offset: 0, cursor: nil)
    dates = (from_date || to_date) ? { range: "custom", from_date:, to_date: } : { range: "last_30_days" }
    filter = Invoices::DateFilter.new(dates)
    raise ArgumentError, filter.error unless filter.valid?

    profile = Profile.find(profile_id)
    first = filter.from_date
    client = authenticated_client(profile, group: "invoiceMetadata")
    while first <= filter.to_date
      last = [ first + KsefInvoiceSyncRange::WINDOW_DAYS - 1, filter.to_date ].min
      query = filter.query_params(from: first, to: last)
      fetch_pages(client, profile, query, page_offset, cursor) do |page|
        page_offset = page.next_offset || 0
        cursor = page.next_cursor
      end
      KsefInvoiceSyncRange.record_completion!(profile, first, last)
      first = last.next_day
    end

    enqueue_detail_sync_if_needed(profile)
  rescue Ksef::ApiRateLimiter::LimitExceeded => e
    enqueue_detail_sync_if_needed(profile)
    self.class.set(wait_until: e.retry_at + RATE_LIMIT_RETRY_BUFFER).perform_later(
      profile_id, from_date: first.iso8601, to_date: filter.to_date.iso8601, page_offset:, cursor:
    )
  end
end
