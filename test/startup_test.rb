# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/provider_helpers"
require "open3"
require "rbconfig"

class StartupTest < Minitest::Test
  include ProviderHelpers

  def test_gives_up_on_an_attempt_that_outlasts_the_window_instead_of_trying_again
    @server.respond_slowly(TIMING[:startup] * 5)
    started = now
    start
    assert_equal 1, @server.requests.size
    assert_operator now - started, :<, TIMING[:startup] * 3
    assert(@logger.lines.any? { it.include?("Could not load flags yet") && it.end_with?(", request timed out)") })
  end

  def test_stops_retrying_at_once_when_shut_down
    @server.respond_with(500)
    starting = Thread.new { start(provider(timing: TIMING.merge(startup: 5))) rescue nil } # standard:disable Style/RescueModifier
    wait_until("the first attempt") { @server.requests.any? }
    seen = @server.requests.size
    shut_down_at = now
    OpenFeature::SDK.shutdown
    starting.join
    assert_operator now - shut_down_at, :<, 1
    sleep TIMING[:startup_retry] * 3
    assert_equal seen, @server.requests.size
  end

  def test_keeps_polling_when_the_host_cuts_start_up_short
    @server.respond_slowly(TIMING[:startup] * 5)
    provider = self.provider
    assert_raises(Timeout::Error) { Timeout.timeout(TIMING[:startup] / 4) { start(provider) } }
    @server.serve(FixtureServer::EXAMPLE)
    wait_until("the flags") { provider.fetch_boolean_value(flag_key: "new-checkout", default_value: false).value }
  end

  def test_loads_the_flags_once_a_server_that_was_down_comes_back
    port = URI(@server.base_url).port
    @server.close
    start
    assert_equal "PROVIDER_NOT_READY", details.error_code
    @server = FixtureServer.new(port:)
    wait_until("the file to load") { details.value }
  end

  def test_runs_the_documented_snippet_to_completion_within_about_5_seconds_when_satee_is_down
    @server.close
    script = <<~RUBY
      require "satee/open_feature"
      OpenFeature::SDK.configure do |config|
        config.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"], base_url: ENV["URL"]))
      end
      puts OpenFeature::SDK.build_client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
    RUBY
    started = now
    out, status = run_ruby(script)
    assert status.success?, out
    assert_equal "false", out.lines.last.strip
    assert_includes 4.0...8.5, now - started
  end

  def test_lets_a_process_that_only_creates_the_provider_exit_by_itself
    script = <<~RUBY
      require "satee/open_feature"
      OpenFeature::SDK.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"], base_url: ENV["URL"]))
    RUBY
    out, status = run_ruby(script)
    assert status.success?, out
  end

  private

  def run_ruby(script)
    env = {"SATEE_SDK_KEY" => FixtureServer::SDK_KEY, "URL" => @server.base_url}
    Open3.capture2e(env, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script)
  end
end
