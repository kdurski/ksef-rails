class DashboardController < ApplicationController
  before_action :authenticate_session!, :load_invoice_profile

  def index
    @filter = Invoices::DateFilter.new(params.permit(:year, :month).merge(range: "month")) if params.key?(:month)
    @filter = Invoices::DateFilter.new({}) unless @filter&.valid?
    @dashboard = Invoices::Dashboard.new(@profile, @filter)
    @valid_until = Time.iso8601(session[:ksef_session_until]).in_time_zone
  end
end
