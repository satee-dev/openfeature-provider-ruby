# frozen_string_literal: true

require "json"
require "open_feature/sdk/isolated"
require_relative "../../../support/virtual_clock"
require_relative "../../../support/fake_transport"
require_relative "../../../support/http_server"
require_relative "../../../support/recording_logger"

RSpec.describe Satee::OpenFeature::Provider, "lifecycle" do
  let(:api) { OpenFeature::SDK::Isolated.create_api }
  let(:clock) { VirtualClock.new }
  let(:transport) { FakeTransport.new }
  let(:options) { {} }
  let(:logger) { RecordingLogger.new }
  let(:provider) { described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", logger:, clock:, transport:, **options) }
  let(:events) { [] }

  before do
    %w[PROVIDER_READY PROVIDER_STALE PROVIDER_ERROR].each do |event|
      api.add_handler(event, ->(details) { events << [event, details[:error_code]] })
    end
  end

  after { api.shutdown }

  def flag_file(revision, variant = "on")
    JSON.generate(
      "metadata" => {"revision" => revision},
      "flags" => {"new-checkout" => {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => variant}}
    )
  end

  def status
    api.build_client.provider_status
  end

  def requests
    transport.etags.dup.tap { transport.etags.clear }
  end

  # Sets the provider on another thread, as a host's boot would, and returns that thread.
  def set_provider
    Thread.new { api.set_provider_and_wait(provider) }.tap { clock.settle(expect_mailbox: true) }
  end

  it "asks for the key's flag file as satee-openfeature-ruby" do
    transport.serve_file(flag_file(42), etag: '"r42"')
    api.set_provider_and_wait(provider)

    expect(transport.uri.to_s).to eq("https://flags.satee.dev/v2/b0c0c965477220edb232a9cabcfb54fc/flags.json")
    expect(transport.user_agent).to eq("satee-openfeature-ruby/#{Satee::OpenFeature::Provider::VERSION}")
  end

  it "is ready once flags load, and serves them" do
    transport.serve_file(flag_file(42), etag: '"r42"')
    api.set_provider_and_wait(provider)

    expect(status).to eq("READY")
    expect(events).to eq([["PROVIDER_READY", nil]])
    expect(api.build_client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)).to be(true)
  end

  it "returns after the startup wait without flags, in error rather than ready" do
    transport.serve_status(503)
    setter = set_provider
    clock.advance(4.999r)
    expect(setter.join(0.1)).to be_nil

    clock.advance(0.001r)
    expect(setter.join(5)).not_to be_nil
    expect { setter.value }.not_to raise_error
    expect(status).to eq("ERROR")
    expect(events).to eq([["PROVIDER_ERROR", "PROVIDER_NOT_READY"]])
  end

  it "tells the host which keys a newer file changed" do
    changed = []
    api.add_handler("PROVIDER_CONFIGURATION_CHANGED", ->(details) { changed << details[:flags_changed] })
    transport.serve_file(flag_file(42), etag: '"r42"')
    api.set_provider_and_wait(provider)

    transport.serve_file(flag_file(43, "off"), etag: '"r43"')
    clock.advance(5)
    expect(changed).to eq([["new-checkout"]])
  end

  it "logs to the host's logger, naming the key only by its last four characters" do
    transport.serve_status(404)
    api.set_provider_and_wait(provider)

    expect(logger.take_categories).to eq([[:error, "key-not-found"]])
    expect(logger.lines.map(&:last)).to all(include("cHd6"))
    expect(logger.lines.map(&:last)).to all(satisfy { |line| !line.include?("7Rq2mXv9KpL4nTz8WbY3cHd6") && !line.include?("b0c0c965477220edb232a9cabcfb54fc") && !line.include?("flags.json") })
  end

  it "logs to standard error when the host supplies no logger" do
    transport.serve_status(404)
    quiet = described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", clock:, transport:)

    expect { api.set_provider_and_wait(quiet) }.to output(/\Asatee-openfeature ERROR: .*ending in cHd6/).to_stderr
  end

  it "polls every five seconds by default" do
    transport.serve_file(flag_file(42), etag: '"r42"')
    api.set_provider_and_wait(provider)
    requests

    clock.advance(4.999r)
    expect(requests).to be_empty
    clock.advance(0.001r)
    expect(requests).to eq(['"r42"'])
  end

  context "with a poll interval under a second" do
    let(:options) { {poll_interval: 0.2} }

    it "polls once a second" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      api.set_provider_and_wait(provider)
      requests

      clock.advance(0.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests.size).to eq(1)
    end
  end

  describe "#shutdown" do
    it "stops polling" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      api.set_provider_and_wait(provider)
      requests
      api.shutdown

      clock.advance(10)
      expect(requests).to be_empty
    end

    it "is safe before init and when called twice" do
      expect {
        provider.shutdown
        provider.shutdown
      }.not_to raise_error
    end

    it "releases an init still waiting on startup" do
      transport.hang
      setter = set_provider
      api.shutdown

      expect(setter.join(5)).not_to be_nil
    end

    it "keeps an init that runs after it from polling" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      api.set_provider_and_wait(provider)
      api.shutdown
      requests

      provider.init
      clock.advance(10)
      expect(requests).to be_empty
    end

    it "stops the poller of an earlier init the SDK runs again" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      api.set_provider_and_wait(provider)
      provider.init
      requests

      clock.advance(5)
      expect(requests).to eq(['"r42"'])
    end

    context "after an exception ended polling" do
      around do |example|
        reporting = Thread.report_on_exception
        Thread.report_on_exception = false
        example.run
      ensure
        Thread.report_on_exception = reporting
      end

      before do
        transport.serve_file(flag_file(42), etag: '"r42"')
        api.set_provider_and_wait(provider)
        transport.break_with(LoadError.new)
        expect { clock.advance(5) }.to raise_error(LoadError)
        transport.serve_file(flag_file(43), etag: '"r43"')
      end

      it "does not raise it again" do
        expect(status).to eq("ERROR")
        expect { api.shutdown }.not_to raise_error
      end

      it "lets another provider replace it without raising it again" do
        other = described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", logger:, clock:, transport:)

        expect { api.set_provider_and_wait(other) }.not_to raise_error
        expect(status).to eq("READY")
      end

      it "lets the provider be set again once shut down" do
        api.shutdown
        api.set_provider_and_wait(provider)

        expect(status).to eq("READY")
      end
    end

    it "leaves a provider set again holding no flags until it loads some" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      api.set_provider_and_wait(provider)
      api.shutdown

      transport.serve_status(404)
      api.set_provider_and_wait(provider)
      expect(api.build_client.fetch_boolean_details(flag_key: "new-checkout", default_value: false))
        .to have_attributes(value: false, error_code: "PROVIDER_NOT_READY")
    end
  end

  it "loads flags over a real socket on the real clock" do
    server = HttpServer.new
    real_transport = Class.new do
      define_singleton_method(:new) do |uri, user_agent:|
        Satee::OpenFeature::Provider::Transport.new(server.uri(uri.path), user_agent:)
      end
    end
    real = described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", logger:, transport: real_transport)
    server.answer(200, {"ETag" => '"r42"'}, flag_file(42))

    api.set_provider_and_wait(real)

    expect(server.next_request.path).to eq("/v2/b0c0c965477220edb232a9cabcfb54fc/flags.json")
    expect(status).to eq("READY")
  ensure
    api.shutdown
    server&.close
  end
end
