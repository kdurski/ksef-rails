# frozen_string_literal: true

class KsefInvoiceSyncRange < ApplicationRecord
  HISTORY_START = Date.new(2022, 1, 1)
  # Leave room for the Warsaw clock change within KSeF's 100-day UTC limit.
  WINDOW_DAYS = 99

  scope :for_profile, ->(profile) {
    where(profile_id: profile.id, host: profile.host, nip: KsefInvoice.normalize_nip(profile.nip))
  }
  scope :completed, -> { where.not(completed_at: nil) }
  scope :pending, -> { where(completed_at: nil) }

  # All list jobs share one Solid Queue concurrency key per profile. Merge adjacent
  # windows, including empty results, only after the final page has been saved.
  def self.record_completion!(profile, first, last)
    first = [ first, HISTORY_START ].max
    last = [ last, Date.yesterday ].min
    return if first > last

    ranges = for_profile(profile)
    transaction do
      adjacent = ranges.completed.where("from_date <= ? AND to_date >= ?", last.next_day, first.prev_day)
      first = [ first, adjacent.minimum(:from_date) ].compact.min
      last = [ last, adjacent.maximum(:to_date) ].compact.max
      adjacent.delete_all
      ranges.pending.where(from_date: first.., to_date: ..last).delete_all
      ranges.create!(from_date: first, to_date: last, completed_at: Time.current)
    end
  end

  def self.next_window(profile)
    ranges = for_profile(profile)
    current = ranges.pending.first
    return current if current

    # The rolling sync owns the most recent dates. Work backwards from its
    # boundary and fill any gaps left by long periods with no worker running.
    last = Invoices::DateFilter.recent_start.prev_day
    ranges.completed.order(to_date: :desc).each do |range|
      next if range.from_date > last
      return build_window(ranges, range.to_date.next_day, last) if range.to_date < last

      last = range.from_date.prev_day
    end
    build_window(ranges, HISTORY_START, last) if last >= HISTORY_START
  end

  def self.build_window(ranges, first, last)
    ranges.new(from_date: [ first, last - WINDOW_DAYS + 1 ].max, to_date: last)
  end
  private_class_method :build_window
end
