# frozen_string_literal: true

module Invoices
  class SyncProgress
    attr_reader :window, :ranges, :checked_days, :total_days, :invoice_count, :xml_count, :xml_retry_at

    def initialize(profile)
      sync = KsefInvoiceSyncRange.for_profile(profile)
      @window = sync.pending.first
      @ranges = sync.completed.order(:from_date).pluck(:from_date, :to_date)
      @checked_days = ranges.sum { |first, last| (last - first).to_i + 1 }
      @total_days = (Date.current - KsefInvoiceSyncRange::HISTORY_START).to_i

      invoices = KsefInvoice.for_profile(profile)
      @invoice_count, @xml_count = invoices.pick(Arel.sql("COUNT(*)"), Arel.sql("COUNT(xml_fetched_at)"))
      if xml_count < invoice_count && !invoices.due_for_xml_fetch.exists?
        @xml_retry_at = invoices.missing_xml.minimum(:next_xml_fetch_at)
      end
    end

    def percent
      total_days.positive? ? checked_days * 100 / total_days : 100
    end

    def complete?
      checked_days >= total_days && invoice_count == xml_count
    end

    def refresh_seconds
      return 0 if complete?
      return 5 if window && !window.retry_at&.future? && !window.failed_at
      return 5 if invoice_count > xml_count && !xml_retry_at

      20
    end
  end
end
