# frozen_string_literal: true

require "test_helper"
require "rake"

class TuiTaskTest < ActiveSupport::TestCase
  def test_profile_argument_overrides_the_environment_and_default
    assert_equal "test.invalid", start_tui("tui[Test]", profile: "prod")
    assert_equal "test.invalid", start_tui("tui[qa]")
  end

  def test_profile_falls_back_to_the_environment_then_the_configured_default
    assert_equal "test.invalid", start_tui("tui", profile: "Test")
    assert_equal "production.invalid", start_tui("tui")
  end

  def test_unknown_profile_exits_without_opening_the_default
    capture_io do
      error = assert_raises(SystemExit) { start_tui("tui[Missing]", profile: "prod") }
      assert_equal 1, error.status
    end
  end

  private

  def start_tui(task, profile: nil)
    original_profile = ENV["PROFILE"]
    original_sync = $stdout.sync
    ENV["PROFILE"] = profile
    config = Ksef::Config.new(File::NULL)
    config.profiles = [
      Ksef::Models::Profile.new(id: "prod", name: "Production", nip: "1111111111", token: "fake", host: "production.invalid"),
      Ksef::Models::Profile.new(id: "qa", name: "Test", nip: "2222222222", token: "fake", host: "test.invalid")
    ]
    config.default_profile_name = "prod"

    Ksef.with_context(Ksef::Context.new(config: config)) do
      Rake.with_application do |rake|
        Rake::Task.define_task(:environment)
        load Rails.root.join("lib/tasks/tui.rake")
        Ksef::I18n.stub(:setup, nil) do
          RatatuiRuby.stub(:run, -> { }) { rake.invoke_task(task) }
        end
      end
      Ksef.current_client.host
    end
  ensure
    ENV["PROFILE"] = original_profile
    $stdout.sync = original_sync
  end
end
