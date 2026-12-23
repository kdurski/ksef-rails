# frozen_string_literal: true

require "test_helper"

class ApiRateLimiterConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  HOST = "quota-concurrency.example"

  def test_global_reservation_blocks_other_workers_until_the_transaction_commits
    first = Ksef::ApiRateLimiter.new(host: HOST, nip: "1111111111")
    second = Ksef::ApiRateLimiter.new(host: HOST, nip: "2222222222")
    KsefApiRateLimit.create!(host: HOST, nip: "*", request_type: "global", caps: { "perHour" => 1 })

    KsefApiQuotaEvent.transaction do
      first.reserve!("POST /auth/challenge")
      assert_waits_for_commit { second.reserve!("GET /invoices/ksef/KSEF-1") }
      assert_waits_for_commit { second.throttle!("POST /auth/challenge", 60) }
    end

    assert_raises(Ksef::ApiRateLimiter::LimitExceeded) { second.reserve!("GET /invoices/ksef/KSEF-1") }
    assert_equal 1, KsefApiQuotaEvent.where(host: HOST).count
  ensure
    KsefApiQuotaEvent.where(host: HOST).delete_all
    KsefApiRateLimit.where(host: HOST).delete_all
  end

  private

  def assert_waits_for_commit
    worker = Thread.new do
      KsefApiQuotaEvent.with_connection do |connection|
        connection.transaction do
          connection.execute("SET LOCAL lock_timeout = '100ms'")
          yield
        end
      end
    rescue ActiveRecord::LockWaitTimeout
      :waiting
    end
    assert_equal :waiting, worker.value
  end
end
