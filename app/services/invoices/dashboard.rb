# frozen_string_literal: true

module Invoices
  class Dashboard
    Supplier = Data.define(:name, :gross, :count)
    Totals = Data.define(:currency, :gross, :net, :vat, :suppliers)

    attr_reader :count, :volume, :totals, :recent, :xml_ready, :unknown_currency_count

    def initialize(profile, filter)
      scope = KsefInvoice.for_profile(profile)
      invoices = scope.in_date_range(filter.from_date, filter.to_date).summaries
        .select(:vat_amount, :permanent_storage_at).to_a

      @count = invoices.size
      @recent = invoices.first(5)
      @xml_ready = invoices.count(&:xml_fetched_at)
      @volume = monthly_volume(scope, filter.from_date)
      @checked_ranges = KsefInvoiceSyncRange.for_profile(profile).completed.pluck(:from_date, :to_date)
      @through = [ filter.to_date, filter.today.yesterday ].min

      groups = invoices.group_by { |invoice| invoice.currency.to_s.strip.upcase }
      @unknown_currency_count = groups.delete("").to_a.size
      @totals = groups.sort_by { |code, rows| [ -rows.size, code ] }.map do |code, rows|
        Totals.new(code, sum(rows, :gross_amount), sum(rows, :net_amount), sum(rows, :vat_amount), top_suppliers(rows))
      end
    end

    def checked?(month)
      last = [ month.end_of_month, @through ].min
      last < month || @checked_ranges.any? { |first, finish| first <= month && finish >= last }
    end

    private

    def monthly_volume(scope, month)
      months = 5.downto(0).map { |offset| month << offset }
      months.reject! { |date| date < KsefInvoiceSyncRange::HISTORY_START }
      counts = months.index_with(0)
      counts[month] = count
      return counts if months.one?

      dates = scope.in_date_range(months.first, month.yesterday).reorder(nil).pluck(:permanent_storage_at, :issue_date)
      dates.each do |stored, issued|
        counts[(stored&.to_date || issued).beginning_of_month] += 1
      end
      counts
    end

    def top_suppliers(rows)
      groups = rows.group_by do |row|
        nip = KsefInvoice.normalize_nip(row.seller_nip).presence
        nip ? [ :nip, nip ] : [ :name, row.seller_name.presence ]
      end
      groups.values.filter_map do |invoices|
        seller = invoices.first
        name = seller.seller_name.presence || seller.seller_nip.presence
        gross = sum(invoices, :gross_amount)
        Supplier.new(name, gross, invoices.size) if name && gross
      end.max_by(5, &:gross)
    end

    # SQLite stores KSeF amounts as strings. Never turn a missing amount into a zero.
    def sum(rows, field)
      rows.sum do |row|
        amount = BigDecimal(row.public_send(field).to_s, exception: false)
        return unless amount&.finite?

        amount
      end
    end
  end
end
