# frozen_string_literal: true

module Invoices
  class LineItem
    AMOUNTS = %w[netAmount vatAmount grossAmount].freeze

    attr_reader :source, :amounts

    def initialize(source)
      @source = source
      @amounts = AMOUNTS.index_with { |key| decimal(source[key]) }
      complete_amounts
    end

    def calculated?(key)
      source[key].blank? && amounts[key].present?
    end

    def before?
      source["beforeCorrection"] == "1"
    end

    def difference_from(previous)
      AMOUNTS.index_with do |key|
        amounts[key] - previous.amounts[key] if amounts[key] && previous.amounts[key]
      end
    end

    private

    def decimal(value)
      text = value.to_s.tr(",", ".")
      BigDecimal(text) if text.match?(/\A[+-]?\d+(?:\.\d+)?\z/)
    end

    def complete_amounts
      return if AMOUNTS.any? { |key| source[key].present? && amounts[key].nil? }

      net, vat, gross = amounts.values_at(*AMOUNTS)
      # Prefer reported amounts over rate-based arithmetic, including rounding differences.
      if !vat && net && gross
        vat = gross - net
      elsif !vat && (net || gross)
        rate = decimal(source["vatRate"])
        rate = 0 if source["vatRate"].to_s.match?(/\A0 (KR|WDT|EX)\z/)
        return unless rate && rate.between?(0, 100)

        tax = net ? net * rate / 100 : gross * rate / (100 + rate)
        vat = tax.round(2, BigDecimal::ROUND_HALF_UP)
      end
      return unless vat

      amounts["vatAmount"] = vat
      amounts["netAmount"] ||= gross - vat if gross
      amounts["grossAmount"] ||= net + vat if net
    end
  end
end
