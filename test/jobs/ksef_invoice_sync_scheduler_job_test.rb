# frozen_string_literal: true

require "test_helper"

class KsefInvoiceSyncSchedulerJobTest < ActiveJob::TestCase
  def setup
    super
    @config_path = File.join(Dir.tmpdir, "ksef_invoice_sync_scheduler_job_test_#{Process.pid}_#{object_id}.yml")
    File.write(@config_path, <<~YAML)
      settings:
        default_host: "api.default.example"
      profiles:
        - name: "HENTO (testowe)"
          id: "hento-testowe"
          nip: "1111111111"
          token: "seed-token"
          host: "api-test.example"
        - name: "HENTO (prod)"
          id: "hento-prod"
          nip: "2222222222"
          token: "prod-seed-token"
          host: "api.example"
    YAML
    Profile.config_file = @config_path
    clear_enqueued_jobs
  end

  def teardown
    Profile.config_file = nil
    FileUtils.rm_f(@config_path)
    clear_enqueued_jobs
    super
  end

  def test_scheduler_enqueues_list_sync_for_all_profiles
    assert_enqueued_jobs 2, only: KsefFetchInvoiceListJob do
      KsefInvoiceSyncSchedulerJob.perform_now
    end
    %w[hento-testowe hento-prod].each do |id|
      assert_enqueued_with(job: KsefInvoiceHistoryJob, args: [ id ])
    end
  end

  def test_scheduler_can_target_one_profile
    assert_enqueued_with(job: KsefFetchInvoiceListJob, args: [ "hento-testowe" ]) do
      KsefInvoiceSyncSchedulerJob.perform_now("hento-testowe")
    end
    assert_enqueued_jobs 1, only: KsefInvoiceHistoryJob
    assert_enqueued_with(job: KsefInvoiceHistoryJob, args: [ "hento-testowe" ])
  end
end
