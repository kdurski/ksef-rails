# frozen_string_literal: true

class KsefApiRateLimit < ApplicationRecord
  # The host represents one KSeF environment reached through one outbound IP.
  def self.key_for(host, nip, group)
    shared = %w[anonymous global].include?(group)
    { host:, nip: shared ? "*" : nip, request_type: group }
  end
end
