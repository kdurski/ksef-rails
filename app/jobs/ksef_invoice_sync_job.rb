# frozen_string_literal: true

class KsefInvoiceSyncJob < ApplicationJob
  queue_as :background
  limits_concurrency key: ->(profile_id, *) { profile_id }, group: "KsefInvoiceSync"
  discard_on ActiveRecord::RecordNotFound

  RATE_LIMIT_RETRY_BUFFER = 1.second

  private

  def authenticated_client(profile, group:, history: false)
    limiter = Ksef::ApiRateLimiter.new(host: profile.host, nip: profile.nip, history:)
    limiter.check!(group)
    # Keep invoice payloads out of the API debug log.
    client = Ksef::Client.new(host: profile.host, rate_limiter: limiter)
    Ksef::Auth.new(client: client, nip: profile.nip, access_token: profile.token).authenticate
    limiter.refresh!(client)
    client
  end

  def fetch_pages(client, profile, query, offset, cursor)
    service = Ksef::Services::InvoiceFindAllService.new(client:, query_body: query)
    service.each_page(offset:, cursor:) do |page|
      page.invoices.each { |invoice| KsefInvoice.upsert_from_ksef_invoice!(invoice, profile:) }
      yield page
    end
  end

  def enqueue_detail_sync_if_needed(profile)
    return unless KsefInvoice.for_profile(profile).due_for_xml_fetch.exists?

    KsefFetchMissingInvoiceDetailsJob.perform_later(profile.id)
  end
end
