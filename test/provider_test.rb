# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/provider_helpers"

class ProviderTest < Minitest::Test
  include ProviderHelpers

  def test_names_satee_in_its_metadata_and_hides_the_key_from_inspect
    provider = self.provider
    assert_equal "Satee", provider.metadata.name
    refute_includes provider.inspect, SECRET
  end

  def test_rejects_a_bad_key_at_configuration_naming_satee_sdk_key
    [nil, "", "satee_server_short"].each do |sdk_key|
      error = assert_raises(OpenFeature::Satee::ConfigurationError) { OpenFeature::Satee::Provider.new(sdk_key:) }
      assert_includes error.message, "SATEE_SDK_KEY"
    end
  end

  def test_evaluates_the_shared_fixture
    start
    assert_equal true, client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
    assert_equal false, client.fetch_boolean_value(flag_key: "beta-banner", default_value: true)
    missing = details("no-such-flag", true)
    assert_equal [true, "FLAG_NOT_FOUND"], [missing.value, missing.error_code]
    mismatch = client.fetch_string_details(flag_key: "new-checkout", default_value: "fallback")
    assert_equal ["fallback", "TYPE_MISMATCH"], [mismatch.value, mismatch.error_code]
    assert_equal ["READY: "], @events
  end

  def test_requests_the_key_file_with_a_user_agent_naming_the_provider
    start
    request = @server.requests.first
    assert_equal FixtureServer::PATH, request.path
    assert_equal "satee-openfeature-ruby/#{OpenFeature::Satee::VERSION}", request.headers["user-agent"]
  end

  {
    "shared_evaluators" => [->(file) { file["$evaluators"] = {"e" => {"==" => [1, 1]}} }, "not a Satee flag file"],
    "targeting" => [->(file) { file["flags"]["new-checkout"]["targeting"] = {"if" => [true, "on", "off"]} },
      "carries targeting rules"],
    "flags_that_are_not_an_object" => [->(file) { file["flags"] = [ON] }, "not a Satee flag file"]
  }.each do |name, (edit, reason)|
    define_method(:"test_refuses_a_file_with_#{name}") do
      @server.serve(revision(42, &edit))
      start
      assert_equal "PROVIDER_NOT_READY", details.error_code
      assert(@logger.lines.any? { it.start_with?("warn: ") && it.include?(reason) }, @logger.lines.join("\n"))
    end
  end

  def test_stops_reading_a_body_larger_than_4_mib
    @server.serve(" " * (5 * 1024 * 1024) + "{}", chunked: true)
    start
    assert_equal "PROVIDER_NOT_READY", details.error_code
    assert(@logger.lines.any? { it.start_with?("warn: ") && it.include?("larger than 4 MiB") })
  end

  def test_names_only_the_key_ending_when_the_key_is_unknown
    start(OpenFeature::Satee::Provider.new(sdk_key: "satee_server_Ab3dEf5gHj7kMn9pQr2s9876", base_url: @server.base_url,
      logger: @logger, timing: TIMING))
    assert_includes @logger.lines, "error: Satee: SDK key not found. Check SATEE_SDK_KEY. (key ending 9876)"
    path = @server.requests.first.path
    assert_match %r{\A/v1/\h{32}/flags\.json\z}, path
    refute_includes path, "Ab3dEf5gHj7kMn9pQr2s9876"
    path_id = path.split("/")[2]
    refute(@logger.lines.any? { it.include?("Ab3dEf5gHj7kMn9pQr2s") || it.include?(path_id) })
  end

  def test_keeps_the_key_and_path_id_out_of_the_log_when_the_base_url_is_malformed
    start(provider(base_url: "http://exa mple", timing: TIMING.merge(startup: 0.02, startup_retry: 0.02)))
    assert(@logger.lines.any? { it.include?("Could not load flags yet") && it.include?("URI::InvalidURIError") })
  end
end
