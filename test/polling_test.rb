# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/provider_helpers"

class PollingTest < Minitest::Test
  include ProviderHelpers

  def changes = events_of("CHANGED")

  def value(key = "new-checkout", default = false) = client.fetch_boolean_value(flag_key: key, default_value: default)

  def etag = FixtureServer.etag_of(FixtureServer::EXAMPLE)

  def test_revalidates_with_the_held_etag_and_keeps_the_flags_on_304
    start
    more_polls(2)
    assert_equal etag, @server.requests.last.headers["if-none-match"]
    assert_equal true, value
    assert_empty changes
  end

  def test_swaps_in_a_higher_revision_and_names_exactly_the_flags_that_changed
    start
    @server.serve(revision(43) { it["flags"]["beta-banner"] = it["flags"]["added"] = ON })
    wait_until("ConfigurationChanged") { changes.any? }
    more_polls(2)
    assert_equal ["CHANGED: added,beta-banner"], changes
    assert_equal true, value("beta-banner")
  end

  {
    "is_removed" => ->(file) { file["flags"].delete("beta-banner") },
    "is_disabled" => ->(file) { file["flags"]["beta-banner"] = ON.merge("state" => "DISABLED", "defaultVariant" => "off") },
    "has_a_variant_value_changed" =>
      ->(file) { file["flags"]["beta-banner"] = ON.merge("variants" => {"on" => false, "off" => false}, "defaultVariant" => "off") }
  }.each do |name, edit|
    define_method(:"test_names_a_flag_as_changed_when_it_#{name}") do
      start
      @server.serve(revision(43, &edit))
      wait_until("ConfigurationChanged") { changes.any? }
      more_polls(2)
      assert_equal ["CHANGED: beta-banner"], changes
    end
  end

  def test_accepts_a_file_with_the_same_revision
    start
    @server.serve(revision(42) { it["flags"]["beta-banner"] = ON })
    wait_until("ConfigurationChanged") { changes.any? }
    assert_equal true, value("beta-banner")
  end

  def test_emits_nothing_when_a_new_revision_leaves_every_flag_as_it_was
    start
    body = revision(43)
    @server.serve(body)
    more_polls(3)
    assert_equal FixtureServer.etag_of(body), @server.requests.last.headers["if-none-match"]
    assert_empty changes
  end

  def test_ignores_a_200_that_carries_the_etag_it_already_holds
    start
    @server.serve(revision(43) { it["flags"]["new-checkout"] = ON.merge("defaultVariant" => "off") }, etag:,
      ignore_if_none_match: true)
    more_polls(3)
    assert_equal true, value
    assert_empty changes
  end

  {
    "broken_json" => "{ not json",
    "a_default_variant_missing_from_variants" =>
      ->(file) { file["flags"]["beta-banner"] = ON.merge("defaultVariant" => "maybe") },
    "a_flag_in_an_unknown_state" => ->(file) { file["flags"]["beta-banner"] = ON.merge("state" => "BROKEN") },
    "a_flag_without_a_state" => ->(file) { file["flags"]["beta-banner"] = ON.except("state") },
    "no_revision" => ->(file) { file["metadata"].delete("revision") },
    "a_lower_revision" => ->(file) { file["metadata"]["revision"] = 41 },
    "a_fractional_revision" => ->(file) { file["metadata"]["revision"] = 42.5 },
    "a_revision_given_as_a_string" => ->(file) { file["metadata"]["revision"] = "43" }
  }.each do |name, body|
    define_method(:"test_keeps_the_held_flags_when_the_next_file_has_#{name}") do
      start
      @server.serve(body.is_a?(String) ? body : revision(43) { |file| body.call(file.merge!("flags" => file["flags"].merge("beta-banner" => ON))) })
      more_polls(3)
      assert_equal false, value("beta-banner", true)
      assert_empty changes
    end
  end

  def test_keeps_the_held_flags_through_a_server_error
    start
    @server.respond_with(500)
    more_polls(3)
    assert_equal true, value
  end

  def test_stops_polling_and_abandons_an_in_flight_request_when_shut_down
    start
    @server.respond_slowly(10)
    more_polls(1)
    shut_down_at = now
    OpenFeature::SDK.shutdown
    assert_operator now - shut_down_at, :<, 1
    wait_until("the request is abandoned") { @server.requests.last.abandoned }
    seen = @server.requests.size
    sleep POLL * 5
    assert_equal seen, @server.requests.size
  end

  def test_runs_a_single_polling_loop_after_a_shutdown_and_a_restart
    provider = start
    @server.respond_slowly(10)
    more_polls(1)
    @server.serve(FixtureServer::EXAMPLE)
    provider.shutdown
    provider.init
    seen = @server.requests.size
    sleep POLL * 10
    assert_includes 2..13, @server.requests.size - seen
  end

  def test_keeps_polling_when_the_logger_throws
    start(provider(logger: ThrowingLogger.new))
    @server.respond_with(500)
    more_polls(3)
    assert_equal true, value
  end

  def test_serves_the_held_flags_after_a_restart_while_satee_is_down
    provider = start(provider(timing: TIMING.merge(stale_after: 60)))
    OpenFeature::SDK.shutdown
    @events.clear
    @server.respond_with(500)
    start(provider)
    assert_equal ["READY: "], @events
    assert_equal OpenFeature::SDK::ProviderState::READY, client.provider_status
    assert_equal true, value
  end

  def test_loads_the_flags_on_a_later_poll_when_start_up_got_none
    @server.respond_with(500)
    start
    assert_equal "PROVIDER_NOT_READY", details.error_code
    @server.serve(FixtureServer::EXAMPLE)
    wait_until("ConfigurationChanged") { changes.any? }
    assert_equal ["CHANGED: beta-banner,new-checkout"], changes
    assert_equal true, value
  end

  {"below_the_floor" => 0.05, "that_is_not_a_number" => Float::NAN, "that_is_a_string" => "1",
   "that_is_huge" => 2**31}.each do |name, interval|
    define_method(:"test_polls_no_faster_than_once_a_second_given_an_interval_#{name}") do
      start(provider(poll_interval: interval, timing: {}))
      seen = @server.requests.size
      sleep 0.3
      assert_equal seen, @server.requests.size
    end
  end
end
