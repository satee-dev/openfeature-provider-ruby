# frozen_string_literal: true

require_relative "fixture_server"

module ProviderHelpers
  POLL = 0.02
  TIMING = {min_poll: POLL, startup: 0.2, startup_retry: 0.05, stale_after: 0.15, refused_poll: 0.1}.freeze
  ON = {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => "on"}.freeze
  SECRET = FixtureServer::SDK_KEY.delete_prefix("satee_server_")
  PATH_ID = FixtureServer::PATH.split("/")[2]

  class RecordingLogger
    attr_reader :lines

    def initialize = @lines = []

    %i[debug info warn error].each { |level| define_method(level) { |line| @lines << "#{level}: #{line}" } }
  end

  # Runs the provider on test-sized timings; timing: nil keeps the production ones.
  class TimedProvider < Satee::OpenFeature::Provider
    def initialize(timing: TIMING, **options)
      @test_timing = timing
      super(**options)
    end

    private

    def timing = @test_timing || super
  end

  class ThrowingLogger
    %i[debug info warn error].each { |level| define_method(level) { |_| raise "logger down" } }
  end

  def setup
    @server = FixtureServer.new
    @logger = RecordingLogger.new
    @events = []
  end

  def teardown
    OpenFeature::SDK.shutdown
    @server.close
    leaks = [SECRET, PATH_ID, @server.base_url]
    (@logger.lines + @events).each { |line| refute(leaks.any? { line.include?(it) }, "leaks the key, path id or URL: #{line}") }
  end

  def provider(**options)
    TimedProvider.new(sdk_key: FixtureServer::SDK_KEY, base_url: @server.base_url, poll_interval: POLL, logger: @logger,
      **options)
  end

  def start(provider = self.provider, domain: "test")
    watch(domain)
    OpenFeature::SDK.set_provider_and_wait(provider, domain:)
    provider
  end

  def watch(domain)
    client = OpenFeature::SDK.build_client(domain:)
    {"READY" => OpenFeature::SDK::ProviderEvent::PROVIDER_READY, "ERROR" => OpenFeature::SDK::ProviderEvent::PROVIDER_ERROR,
     "STALE" => OpenFeature::SDK::ProviderEvent::PROVIDER_STALE}.each do |name, type|
      client.add_handler(type) { |details| @events << "#{name}: #{details[:message]}" }
    end
    client.add_handler(OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED) do |details|
      @events << "CHANGED: #{details[:flags_changed].sort.join(",")}"
    end
  end

  def client(domain = "test") = OpenFeature::SDK.build_client(domain:)

  def details(key = "new-checkout", default = false) = client.fetch_boolean_details(flag_key: key, default_value: default)

  def events_of(name) = @events.select { it.start_with?("#{name}:") }

  def wait_until(what, within: 3)
    deadline = now + within
    until yield
      flunk "timed out waiting for #{what}" if now > deadline
      sleep 0.005
    end
  end

  def more_polls(count)
    target = @server.requests.size + count
    wait_until("#{count} more polls") { @server.requests.size >= target }
  end

  def revision(number, &edit)
    file = JSON.parse(FixtureServer::EXAMPLE)
    file["metadata"]["revision"] = number
    edit&.call(file)
    JSON.generate(file)
  end

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
