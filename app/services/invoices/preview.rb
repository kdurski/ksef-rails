# frozen_string_literal: true

module Invoices
  class Preview
    PAYMENT_METHODS = {
      "1" => "Cash", "2" => "Credit / Debit Card", "3" => "Voucher", "4" => "Cheque",
      "5" => "Credit", "6" => "Bank transfer", "7" => "Mobile payment"
    }.freeze

    attr_reader :details, :lines

    def initialize(invoice)
      @invoice = invoice
      @details = invoice.details
      @lines = details.items.map { |item| LineItem.new(item) }
    end

    def correction?
      KsefInvoice.correction_type?(@invoice.invoice_type || details.invoice_type) || details["originals"].present?
    end

    def payment_status
      return "Paid" if details["paid"] == "1" || details["partialPayment"] == "2"
      return "Partially paid" if details["partialPayment"] == "1"

      "Unknown"
    end

    def payments
      deadlines = details["deadlines"].presence || Array(details.payment_due_date)
      {
        "Payment status at issue" => payment_status,
        "Payment date" => details["paymentDate"],
        "Payment method" => PAYMENT_METHODS.fetch(details["paymentCode"], details.payment_method),
        "Payment deadline" => deadlines.join(", ").presence
      }.compact
    end

    def dates
      {
        "Issue date" => @invoice.issue_date,
        "Sale date" => details["saleDate"],
        "Billing period" => [ details["periodFrom"], details["periodTo"] ].compact.join(" – ").presence,
        "Stored in KSeF" => @invoice.permanent_storage_at&.in_time_zone&.to_date,
        "Place of issue" => details["issuePlace"]
      }.compact
    end

    def parties
      contacts = Array(details["sellerContacts"]).map { |entry| entry.values_at("email", "phone").compact.join(" · ") }
      customer = "Customer number #{details['customerNumber']}" if details["customerNumber"]
      {
        "Seller" => [ @invoice.seller_name, @invoice.seller_nip, @invoice.seller_address, contacts ],
        "Buyer" => [ @invoice.buyer_name, @invoice.buyer_nip, @invoice.buyer_address, [ customer ].compact ]
      }.reject { |_, values| values.all?(&:blank?) }
    end

    def metadata
      raw = @invoice.raw_metadata || {}
      {
        "Invoicing mode" => raw["invoicingMode"],
        "Form" => raw.dig("formCode", "systemCode"),
        "Schema version" => raw.dig("formCode", "schemaVersion"),
        "Stored in KSeF" => @invoice.permanent_storage_at&.in_time_zone&.strftime("%Y-%m-%d %H:%M:%S %Z")
      }.compact_blank
    end

    def additional_information
      rows = Array(details["notes"]).map do |note|
        label = note["key"] || "Note"
        label = "#{label} · line #{note['position']}" if note["position"]
        [ label, note["value"] ]
      end
      { "orders" => "Order", "contracts" => "Contract" }.each do |key, label|
        Array(details[key]).each { |entry| rows << [ label, entry.values_at("number", "date").compact.join(" · ") ] }
      end
      Array(details["dispatchNotes"]).each { |value| rows << [ "Dispatch note (WZ)", value ] }
      Array(details["thirdParties"]).each do |party|
        role = party["roleDescription"] || { "2" => "Recipient", "5" => "Invoice issuer" }[party["role"]]
        nip = "NIP #{party['nip']}" if party["nip"]
        rows << [ role || "Third party", [ party["name"], nip, party["address"] ].compact.join(" · ") ]
      end
      Array(details["footers"]).each { |value| rows << [ "Footer", value ] }
      rows.reject { |_, value| value.blank? }
    end

    def calculated?
      lines.any? { |line| LineItem::AMOUNTS.any? { |key| line.calculated?(key) } }
    end

    # Pair only a unique before/after match. Unmatched lines retain their XML order.
    def line_groups
      return lines.map { |line| [ line ] } unless correction? && lines.any?(&:before?)

      groups = lines.group_by { |line| correction_key(line) }
      lines.filter_map do |line|
        group = groups.fetch(correction_key(line))
        next [ line ] unless group.size == 2 && group.one?(&:before?)
        next unless line == group.first

        group.first.before? ? group : group.reverse
      end
    end

    private

    def correction_key(line)
      item = line.source
      return [ :id, item["lineId"] ] if item["lineId"]
      return line if details["originals"].to_a.size > 1 || item["position"].blank?

      [ :position, item["position"] ]
    end
  end
end
