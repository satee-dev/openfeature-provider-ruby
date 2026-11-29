# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/provider_helpers"

class StatusTest < Minitest::Test
  include ProviderHelpers

  NOT_FOUND = "SDK key not found. Check SATEE_SDK_KEY."
  NO_LONGER_VALID = "SDK key no longer valid"
  REFUSED = "Request refused (403). Check SATEE_SDK_KEY and the base URL."
  NOT_LOADED = "Could not load flags yet"
  STALE = "Could not refresh flags; serving the last good values"

  def status = client.provider_status

  def recovered = wait_until("Ready") { events_of("READY").size == 1 }

  def test_retries_until_the_start_up_window_ends_then_reports_error_once_and_recovers_to_ready
    @server.respond_with(500)
    started = now
    start
    assert_operator now - started, :>=, TIMING[:startup] - TIMING[:startup_retry]
    attempts = @server.requests.size
    assert_includes 2..(TIMING[:startup] / TIMING[:startup_retry] + 1), attempts
    assert_equal OpenFeature::SDK::ProviderState::ERROR, status
    assert_equal "PROVIDER_NOT_READY", details.error_code
    assert_equal attempts, @logger.lines.count { it.include?("poll failed") && it.include?("HTTP 500") }
    more_polls(5)
    assert_equal ["ERROR: #{NOT_LOADED}"], @events
    @server.serve(FixtureServer::EXAMPLE)
    recovered
    assert_equal OpenFeature::SDK::ProviderState::READY, status
    assert_equal true, details.value
  end

  def test_still_reports_error_and_ready_when_the_logger_throws
    @server.respond_with(500)
    capture_io do
      start(provider(logger: ThrowingLogger.new))
      assert_equal ["ERROR: #{NOT_LOADED}"], @events
      @server.serve(FixtureServer::EXAMPLE)
      recovered
    end
  end

  def test_says_once_on_stderr_that_the_logger_threw_and_moves_its_lines_there
    @server.respond_with(500)
    _, stderr = capture_io do
      start(provider(logger: ThrowingLogger.new))
      more_polls(2)
    end
    notice = "Satee: the logger raised RuntimeError; provider lines go to stderr from now on\n"
    assert_equal notice, stderr.lines.first
    assert_equal 1, stderr.lines.count(notice)
    assert_includes stderr.lines, "Satee: Could not load flags yet (key ending #{SECRET[-4..]}, HTTP 500)\n"
    refute_includes stderr, SECRET
  end

  [[404, NOT_FOUND], [403, REFUSED]].each do |code, message|
    define_method(:"test_reports_a_#{code}_at_start_without_retrying_polls_slowly_and_recovers") do
      @server.respond_with(code)
      start
      assert_equal 1, @server.requests.size
      assert_equal ["ERROR: #{message}"], @events
      assert_equal "PROVIDER_NOT_READY", details.error_code
      started = now
      more_polls(2)
      assert_operator now - started, :>=, TIMING[:refused_poll] * 1.5
      assert_equal ["ERROR: #{message}"], @events
      @server.serve(FixtureServer::EXAMPLE)
      recovered
      assert_equal true, details.value
      recovered_at = now
      more_polls(3)
      assert_operator now - recovered_at, :<, TIMING[:refused_poll] * 2
    end
  end

  [[404, NO_LONGER_VALID], [403, REFUSED]].each do |code, message|
    define_method(:"test_keeps_the_last_good_flags_through_a_#{code}_once_loaded") do
      start
      @server.respond_with(code)
      wait_until("Error") { events_of("ERROR").any? }
      more_polls(2)
      assert_equal ["ERROR: #{message}"], events_of("ERROR")
      assert_equal OpenFeature::SDK::ProviderState::ERROR, status
      assert_equal true, details.value
      @server.serve(FixtureServer::EXAMPLE)
      wait_until("Ready") { events_of("READY").size == 2 }
    end
  end

  def test_reports_stale_once_no_poll_has_succeeded_for_a_while_then_recovers_to_ready
    start
    failing_since = now
    @server.respond_with(500)
    wait_until("Stale") { events_of("STALE").any? }
    assert_operator now - failing_since, :>=, TIMING[:stale_after] - POLL
    more_polls(3)
    assert_equal ["STALE: #{STALE}"], events_of("STALE")
    assert_equal OpenFeature::SDK::ProviderState::STALE, status
    assert_equal true, details.value
    @server.serve(FixtureServer::EXAMPLE)
    wait_until("Ready") { events_of("READY").size == 2 }
    assert_equal OpenFeature::SDK::ProviderState::READY, status
  end

  def test_escalates_stale_to_error_reports_each_new_refusal_and_never_falls_back_to_stale
    start
    @server.respond_with(500)
    wait_until("Stale") { events_of("STALE").any? }
    @server.respond_with(403)
    wait_until("Error for the 403") { events_of("ERROR").size == 1 }
    @server.respond_with(404)
    wait_until("Error for the 404") { events_of("ERROR").size == 2 }
    @server.respond_with(500)
    more_polls(3)
    assert_equal ["READY: ", "STALE: #{STALE}", "ERROR: #{REFUSED}", "ERROR: #{NO_LONGER_VALID}"], @events
  end

  def test_reports_an_ignored_file_once_however_often_it_is_served_and_keeps_the_last_good_flags
    start
    @server.serve("{ not json")
    more_polls(4)
    assert_equal 1, @logger.lines.count { it.include?("ignored a flag file") }
    assert_equal true, details.value
  end

  def test_warns_once_about_a_file_it_rejects_and_keeps_the_last_good_flags
    start
    @server.serve(revision(43) { it["flags"]["new-checkout"] = ProviderHelpers::ON.merge("state" => "BROKEN") })
    more_polls(4)
    assert_equal ["warn: Satee: ignored a flag file for key ending 4Pj6 (file is not a valid flagd configuration)"],
      @logger.lines.reject { it.start_with?("debug: ") }
    assert_equal true, details.value
  end
end
