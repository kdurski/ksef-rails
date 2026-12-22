# frozen_string_literal: true

class KsefInvoiceSyncSchedulerJob < ApplicationJob
  queue_as :background

  def perform(profile_id = nil)
    profiles = profile_id.present? ? [ Profile.find(profile_id) ] : Profile.all

    profiles.each do |profile|
      KsefFetchInvoiceListJob.perform_later(profile.id)
      KsefInvoiceHistoryJob.perform_later(profile.id)
    end
  end
end
