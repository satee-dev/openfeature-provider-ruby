# frozen_string_literal: true

require "digest"
require "json"
require "open_feature/sdk/isolated"
require_relative "virtual_clock"
require_relative "fake_transport"
require_relative "recording_logger"

# Runs the conformance suite's steps against one provider, as ONBOARDING.md describes: a fake server behind the
# transport seam, a virtual clock, a recording logger, and the OpenFeature SDK the host would use. Mixed into an
# example group; each step raises on a mismatch through RSpec's expectations.
module ConformanceSteps
  SUITE = File.expand_path("../conformance", __dir__)
  FIXTURE_KEY = "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6"
  CAPABILITIES = %w[status events stale logs non-string-targeting-key].freeze
  EVENTS = %w[PROVIDER_READY PROVIDER_STALE PROVIDER_ERROR PROVIDER_CONFIGURATION_CHANGED].freeze

  def self.read(path)
    JSON.parse(File.read(File.join(SUITE, path)))
  end

  def self.fixture(path)
    File.binread(File.join(SUITE, "fixtures/flag-files", path))
  end

  def self.missing(requires)
    Array(requires) - CAPABILITIES
  end

  def conformance_api
    @conformance_api ||= OpenFeature::SDK::Isolated.create_api.tap do |api|
      EVENTS.each { |type| api.add_handler(type, ->(details) { delivered_events << [type, details] }) }
    end
  end

  def clock = @clock ||= VirtualClock.new

  def transport = @transport ||= FakeTransport.new

  def logger = @logger ||= RecordingLogger.new

  def delivered_events = @delivered_events ||= []

  def client = conformance_api.build_client

  def create_provider(**options)
    Satee::OpenFeature::Provider.new(**options, logger:, clock:, transport:)
  end

  def run_step(step, sdk_key: nil, options: {})
    perform_step(step, sdk_key:, options:)
    clock.settle
  end

  def perform_step(step, sdk_key:, options:)
    case step.fetch("step")
    in "serve" then serve(step)
    in "start" then start(sdk_key, options)
    in "advance" then clock.advance(Rational(step.fetch("ms"), 1000))
    in "expectStartup" then expect_startup(step.fetch("completed"))
    in "expectRequests" then expect_requests(step)
    in "evaluate" then evaluate(step)
    in "expectStatus" then expect(client.provider_status).to eq(step.fetch("status"))
    in "expectEvents" then expect_events(step.fetch("events"))
    in "expectLogs" then expect(logger.take_categories).to match_array(step.fetch("lines").map { |line| [line.fetch("level").to_sym, line.fetch("category")] })
    end
  end

  def serve(step)
    if step.key?("file")
      transport.serve_file(ConformanceSteps.fixture(step.dig("file", "fixture")), etag: step.dig("file", "etag"))
    elsif step.key?("status")
      transport.serve_status(step.fetch("status"), retry_after: retry_after(step["retryAfter"]))
    else
      transport.hang
    end
  end

  def retry_after(value)
    return value unless value.is_a?(Hash)

    -> { (clock.wall_now + value.fetch("dateInSeconds")).httpdate }
  end

  def start(sdk_key, options)
    provider_options = {}
    provider_options[:sdk_key] = sdk_key if sdk_key
    provider_options[:poll_interval] = Rational(options["pollIntervalMs"], 1000) if options.key?("pollIntervalMs")
    provider = create_provider(**provider_options)
    @startup = Thread.new { conformance_api.set_provider_and_wait(provider) }
    clock.settle(expect_mailbox: true)
  end

  def expect_startup(completed)
    if completed
      expect(@startup.join(0.5)).not_to be_nil, "startup has not returned"
    else
      expect(@startup.join(0.1)).to be_nil, "startup has returned"
    end
  end

  # The fake transport stands in for the server: the path and User-Agent are what the provider built it with, and
  # If-None-Match is the ETag of each request.
  def requests_since
    etags = transport.etags.dup.tap { transport.etags.clear }
    etags.map do |etag|
      headers = {"user-agent" => transport.user_agent, "if-none-match" => etag}.compact
      {path: transport.uri.path, query: transport.uri.query, headers:}
    end
  end

  def expect_requests(step)
    requests = requests_since
    if step.key?("count")
      expect(requests.size).to eq(step.fetch("count"))
    else
      expect(requests.size).to be_between(step.fetch("min"), step.fetch("max"))
    end
    each = step.fetch("each", {})
    requests.each do |request|
      expect(request).to include(path: each.fetch("path"), query: nil) if each.key?("path")
      each.fetch("headers", {}).each do |name, value|
        actual = request[:headers][name.downcase]
        value.is_a?(Hash) ? expect(actual).to(match(whole_value(value.fetch("pattern")))) : expect(actual).to(eq(value))
      end
      each.fetch("absentHeaders", []).each { |name| expect(request[:headers]).not_to have_key(name.downcase) }
    end
  end

  # Ruby's ^ and $ match at line breaks; the suite's patterns must match the whole value.
  def whole_value(pattern)
    /\A(?:#{pattern.delete_prefix("^").delete_suffix("$")})\z/
  end

  # A context is passed only when the step names a targeting key, so a step without one has no context at all.
  def evaluation_context(step)
    OpenFeature::SDK::EvaluationContext.new(targeting_key: step.fetch("targetingKey")) if step.key?("targetingKey")
  end

  def evaluate(step)
    evaluation = Thread.new do
      client.public_send(:"fetch_#{step.fetch("type")}_details", flag_key: step.fetch("flag"), default_value: step.fetch("default"),
        evaluation_context: evaluation_context(step))
    end
    expect(evaluation.join(2)).not_to be_nil, "the evaluation did not return"
    details = evaluation.value
    expected = step.fetch("expect")
    expect(details.value).to eq(expected.fetch("value"))
    expect(details.reason).to eq(expected.fetch("reason"))
    expect(details.variant).to eq(expected["variant"])
    expect(details.error_code).to eq(expected["errorCode"])
  end

  def expect_events(expected)
    remaining = delivered_events.dup.tap { delivered_events.clear }
    expected.sort_by { |event| event["optional"] ? 1 : 0 }.each do |event|
      index = remaining.index { |type, details| event_matches?(event, type, details) }
      expect(index).not_to be_nil, "#{event} was not delivered; got #{remaining}" unless event["optional"]
      remaining.delete_at(index) if index
    end
    expect(remaining).to be_empty, "unexpected events: #{remaining}"
  end

  def event_matches?(event, type, details)
    type == event.fetch("type") &&
      (!event.key?("errorCode") || details[:error_code] == event["errorCode"]) &&
      (!event.key?("flagsChanged") || Array(details[:flags_changed]).sort == event["flagsChanged"].sort)
  end

  # No line at any level may contain the key, its body, the path ID or the request path.
  def expect_no_leaks(keys)
    secrets = keys.reject { |key| key.strip.empty? }.flat_map do |key|
      body = key.sub(/\Asatee_(server|client)_/, "")
      path_id = Digest::SHA256.hexdigest("satee-flags-v1:#{body}")[0, 32]
      [key, body, path_id, "/v2/#{path_id}/flags.json"]
    end
    leaked = logger.lines.select { |_, message| secrets.any? { |secret| message.include?(secret) } }
    expect(leaked).to be_empty, "log lines leak the key: #{leaked}"
  end
end
