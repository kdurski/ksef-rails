# frozen_string_literal: true

require "time"

module Ksef
  module Services
    class InvoiceFindAllService
      Page = Data.define(:invoices, :next_offset, :next_cursor)
      DATE_FIELDS = {
        "PermanentStorage" => "permanentStorageDate",
        "Invoicing" => "invoicingDate",
        "Issue" => "issueDate"
      }.freeze

      def initialize(client:, query_body:)
        @client = client
        @query_body = query_body
      end

      def call
        invoices = []
        each_page { |page| invoices.concat(page.invoices) }
        invoices
      end

      # The sync job saves each page and can resume from its next position after a quota pause.
      def each_page(offset: 0, cursor: nil)
        raise Ksef::InvoiceError, "query_body must be a Hash" unless @query_body.is_a?(Hash)

        seen_invoices = Set.new
        pages_in_range = Set.new
        loop do
          response = fetch_page(offset, cursor)
          invoices = response["invoices"]
          raise Ksef::InvoiceError, "Invalid invoices payload" unless invoices.is_a?(Array)

          invoices = invoices.map { |invoice| normalize_invoice_data(invoice) }
          next_offset, next_cursor = next_position(response, invoices, offset, cursor)

          # A new date range can overlap multiple pages at the same timestamp.
          # Repeating a page within the same range, however, cannot advance the query.
          if next_offset && !pages_in_range.add?(invoices.pluck("ksefNumber"))
            raise Ksef::InvoiceError, "KSeF repeated a page without advancing"
          end
          pages_in_range.clear if next_offset == 0
          invoices.select! { |invoice| seen_invoices.add?(invoice["ksefNumber"] || invoice) }

          yield Page.new(invoices, next_offset, next_cursor)
          break unless next_offset

          offset, cursor = next_offset, next_cursor
        end
      end

      private

      def fetch_page(offset, cursor)
        query = @query_body
        if cursor
          query = @query_body.with_indifferent_access
          query[:dateRange] = query.fetch(:dateRange).merge(from: cursor)
        end

        path = "/invoices/query/metadata?pageSize=100&sortOrder=Asc&pageOffset=#{Integer(offset)}"
        response = @client.post(path, query)
        raise Ksef::InvoiceError, "Invalid invoice list response" unless response.is_a?(Hash)

        if response["error"]
          raise Ksef::InvoiceError.new(response["error"], http_status: response["http_status"])
        end
        response
      end

      def next_position(response, invoices, offset, cursor)
        return [ nil, nil ] unless response["hasMore"] == true
        raise Ksef::InvoiceError, "Empty intermediate page" if invoices.empty?
        return [ offset + 1, cursor ] unless response["isTruncated"] == true

        range = @query_body.with_indifferent_access.fetch(:dateRange, {})
        field = DATE_FIELDS[range[:dateType]]
        timestamp = invoices.last[field]
        if field == "issueDate"
          timestamp = Date.iso8601(timestamp.to_s).beginning_of_day.iso8601
        end
        if Time.iso8601(timestamp.to_s) <= Time.iso8601((cursor || range[:from]).to_s)
          raise Ksef::InvoiceError, "KSeF pagination did not advance"
        end

        [ 0, timestamp ]
      rescue ArgumentError
        raise Ksef::InvoiceError, "Invalid date for KSeF pagination"
      end

      def normalize_invoice_data(invoice)
        raise Ksef::InvoiceError, "Invalid invoice entry" unless invoice.is_a?(Hash)

        invoice.deep_stringify_keys
      end
    end
  end
end
