require "csv"

class InvoicesController < ApplicationController
  before_action :authenticate_session!
  before_action :load_invoice_profile
  before_action :build_filter, only: [ :index, :show, :download_csv, :sync ]
  before_action :load_invoice, only: [ :show, :xml, :download ]
  before_action :require_xml, only: [ :xml, :download ]

  def index
    @progress = Invoices::SyncProgress.new(@profile)
    @invoices = @filter.valid? ? filtered_invoices.to_a : []
    @last_metadata_at = @invoices.filter_map(&:metadata_fetched_at).max
    pending = @invoices.reject(&:xml_fetched_at)
    @xml_ready = @invoices.size - pending.size
    if pending.any? && pending.all? { |invoice| invoice.next_xml_fetch_at&.future? }
      @next_xml_at = pending.map(&:next_xml_fetch_at).min
    end
  end

  def sync_progress
    render partial: "sync_progress", locals: { progress: Invoices::SyncProgress.new(@profile) }
  end

  def sync
    location = invoices_path(@filter.request_params)
    unless @filter.valid?
      redirect_to location, alert: @filter.error, status: :see_other
      return
    end

    job = enqueue_job(
      KsefFetchInvoiceListJob, @profile.id, from_date: @filter.from_date.iso8601, to_date: @filter.to_date.iso8601
    )
    if job
      redirect_to location, notice: "Sync queued. Reload the list in a moment to see new invoices.", status: :see_other
    else
      redirect_to location, alert: "Could not queue the sync. Please try again.", status: :see_other
    end
  end

  def download_csv
    unless @filter.valid?
      redirect_to invoices_path(@filter.request_params), alert: @filter.error
      return
    end

    send_data invoices_to_csv(filtered_invoices),
      filename: "invoices-#{Date.current.iso8601}.csv",
      type: "text/csv; charset=utf-8",
      disposition: "attachment"
  end

  def show
    @details = @invoice.details
    @preview = Invoices::Preview.new(@invoice)
    ids = Array(@details["originals"]).filter_map { |original| original["ksefNumber"] }
    @local_originals = KsefInvoice.for_profile(@profile).where(ksef_number: ids).pluck(:ksef_number).to_set
  end

  def xml
    render plain: @invoice.xml, content_type: "application/xml"
  end

  def download
    send_data @invoice.xml, filename: "#{@invoice.ksef_number}.xml", type: "application/xml", disposition: "attachment"
  end

  private

  def build_filter
    @filter = Invoices::DateFilter.new(params)
  end

  def filtered_invoices
    KsefInvoice.for_profile(@profile).in_date_range(@filter.from_date, @filter.to_date).summaries
  end

  def load_invoice
    @invoice = KsefInvoice.for_profile(@profile).find_by!(ksef_number: params[:id])
  end

  def require_xml
    return if @invoice.xml.present?

    render plain: "Invoice XML has not been synced yet.", status: :conflict
  end

  def invoices_to_csv(invoices)
    CSV.generate do |csv|
      csv << [
        "Invoice issue date",
        "Seller name",
        "Net total amount (excluding VAT)",
        "Total amount including VAT",
        "Currency"
      ]

      invoices.each do |invoice|
        csv << [
          invoice.issue_date,
          sanitize_csv_text_cell(invoice.seller_name),
          invoice.net_amount,
          invoice.gross_amount,
          invoice.currency
        ]
      end
    end
  end

  def sanitize_csv_text_cell(value)
    return value if value.blank?
    return value unless value.match?(/\A[[:space:]]*[=+\-@]/)

    "'#{value}"
  end
end
