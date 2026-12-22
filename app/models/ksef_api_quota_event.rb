# frozen_string_literal: true

class KsefApiQuotaEvent < ApplicationRecord
  validates :host, :nip, :request_type, :occurred_at, presence: true
end
