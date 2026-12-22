# frozen_string_literal: true

module InvoicesHelper
  def correction_badge(invoice)
    return unless KsefInvoice.correction_type?(invoice.invoice_type)

    tag.span "Correction", class: "shrink-0 rounded-full border border-amber-200 bg-amber-50 px-2 py-0.5 text-xs font-semibold text-amber-900"
  end

  def invoice_amount(value)
    return "—" if value.blank?

    number_with_precision(value, precision: 2, delimiter: " ")
  end

  def invoice_rate(value)
    return "—" if value.blank?

    value.match?(/\A\d+(?:[.,]\d+)?\z/) ? "#{value}%" : value
  end

  def invoice_copy_button(value, label)
    button_tag "Copy", type: "button", class: "cursor-pointer text-xs font-medium text-indigo-700 hover:underline",
      aria: { label: "Copy #{label}", live: "polite" },
      data: { controller: "clipboard", action: "clipboard#copy", clipboard_text_value: value }
  end
end
