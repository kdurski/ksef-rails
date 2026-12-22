# frozen_string_literal: true

class KsefInvoice < ApplicationRecord
  XML_RETRY_BASE_DELAY = 10.minutes
  XML_RETRY_MAX_DELAY = 6.hours

  validates :profile_id, :host, :nip, :ksef_number, presence: true
  validates :ksef_number, uniqueness: { scope: [ :profile_id, :host, :nip ] }

  scope :for_profile, ->(profile) {
    where(profile_id: profile.id, host: profile.host, nip: normalize_nip(profile.nip))
  }
  scope :in_date_range, ->(from, to) {
    where(permanent_storage_at: from.beginning_of_day...to.next_day.beginning_of_day)
      .or(where(permanent_storage_at: nil, issue_date: from..to))
      .order(Arel.sql("COALESCE(permanent_storage_at, issue_date) DESC"), ksef_number: :desc)
  }
  scope :summaries, -> {
    select(:ksef_number, :invoice_number, :issue_date, :invoice_type, :seller_name, :seller_nip,
      :currency, :net_amount, :gross_amount, :metadata_fetched_at, :xml_fetched_at, :next_xml_fetch_at)
  }

  delegate :items, :seller_address, :buyer_address, :payment_due_date, :payment_method, to: :details

  scope :missing_xml, -> {
    where(xml_fetched_at: nil).where.not(ksef_number: [ nil, "" ])
  }
  scope :due_for_xml_fetch, ->(now = Time.current) {
    missing_xml
      .where("next_xml_fetch_at IS NULL OR next_xml_fetch_at <= ?", now)
      .order(issue_date: :desc, created_at: :asc)
  }

  class << self
    def correction_type?(type)
      type.to_s.upcase.start_with?("KOR")
    end

    def upsert_from_ksef_invoice!(ksef_invoice, profile:, fetched_at: Time.current)
      invoice = coerce_invoice(ksef_invoice)
      record = for_profile(profile).find_or_initialize_by(ksef_number: invoice.ksef_number)

      record.assign_profile!(profile)
      record.assign_invoice_summary!(invoice)
      record.raw_metadata = invoice.raw_data
      record.permanent_storage_at = invoice["permanentStorageDate"]
      record.metadata_fetched_at = fetched_at
      record.save!
      record
    end

    def normalize_nip(value)
      value.to_s.gsub(/\D/, "")
    end

    private

    def coerce_invoice(value)
      return value if value.is_a?(Ksef::Models::Invoice)

      Ksef::Models::Invoice.new(deep_stringify_keys(value || {}))
    end

    def deep_stringify_keys(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, nested_value), memo|
          memo[key.to_s] = deep_stringify_keys(nested_value)
        end
      when Array
        value.map { |item| deep_stringify_keys(item) }
      else
        value
      end
    end
  end

  def mark_xml_fetched!(ksef_invoice, fetched_at: Time.current)
    invoice = self.class.send(:coerce_invoice, ksef_invoice)
    # The list owns the summary and original metadata. XML supplies line items and payment details.
    assign_invoice_summary!(invoice) unless metadata_fetched_at
    self.raw_metadata ||= {}
    self.xml = invoice.xml
    @details = nil
    self.xml_fetched_at = fetched_at
    self.next_xml_fetch_at = nil
    self.xml_fetch_attempts = 0
    self.last_sync_error = nil
    save!
  end

  def mark_xml_fetch_failed!(error, now: Time.current)
    self.xml_fetch_attempts += 1
    self.last_sync_error = error.message
    self.next_xml_fetch_at = now + xml_retry_delay
    save!
  end

  def assign_profile!(profile)
    self.profile_id = profile.id
    self.profile_name = profile.name
    self.nip = self.class.normalize_nip(profile.nip)
    self.host = profile.host
  end

  def assign_invoice_summary!(invoice)
    self.ksef_number = invoice.ksef_number
    self.invoice_number = invoice.invoice_number
    self.issue_date = parse_date(invoice.issue_date)
    self.invoice_type = invoice.invoice_type
    self.seller_name = invoice.seller_name
    self.seller_nip = invoice.seller_nip
    self.buyer_name = invoice.buyer_name
    identifier = invoice.dig("buyer", "identifier")
    self.buyer_nip = invoice.buyer_nip || (identifier["value"] if identifier&.dig("type") == "Nip")
    self.currency = invoice.currency
    self.net_amount = invoice.net_amount
    self.gross_amount = invoice.gross_amount
    self.vat_amount = invoice.vat_amount
  end

  def details
    @details ||= if xml.present?
      data = Ksef::Services::InvoiceXmlMapper.new(ksef_number: ksef_number).call(xml)
      Ksef::Models::Invoice.new(data)
    else
      Ksef::Models::Invoice.new(raw_metadata)
    end
  end

  private

  def parse_date(value)
    return nil if value.blank?

    Date.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

  def xml_retry_delay
    [ XML_RETRY_BASE_DELAY * xml_fetch_attempts, XML_RETRY_MAX_DELAY ].min
  end
end
