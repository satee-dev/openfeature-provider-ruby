# frozen_string_literal: true

require "json"
require "open_feature/sdk/isolated"
require_relative "../../../support/http_server"
require_relative "../../../support/recording_logger"

RSpec.describe Satee::OpenFeature::Provider, "in a forked child" do
  let(:server) { HttpServer.new }
  let(:api) { OpenFeature::SDK::Isolated.create_api }
  let(:provider) do
    http = server
    transport = Class.new do
      define_singleton_method(:new) do |uri, user_agent:|
        Satee::OpenFeature::Provider::Transport.new(http.uri(uri.path), user_agent:)
      end
    end
    described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", poll_interval: 1, logger: RecordingLogger.new, transport:)
  end
  let(:children) { [] }

  after do
    children.each do |pid|
      Process.kill(:KILL, pid)
    rescue Errno::ESRCH
      nil
    ensure
      Process.wait(pid)
    end
    api.shutdown
    server.close
  end

  def flag_file(revision, variant)
    JSON.generate(
      "metadata" => {"revision" => revision},
      "flags" => {"new-checkout" => {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => variant}}
    )
  end

  def load_flags
    server.answer(200, {"ETag" => '"r42"'}, flag_file(42, "off"))
    api.set_provider_and_wait(provider)
  end

  def serve_new_flags
    10.times { server.answer(200, {"ETag" => '"r43"'}, flag_file(43, "on")) }
  end

  def new_checkout
    api.build_client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
  end

  def polling_threads
    Thread.list.count { |thread| thread.name == "satee-flags" && thread.alive? }
  end

  def new_checkout_within(seconds)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    sleep(0.05) until new_checkout || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    new_checkout
  end

  # Runs the block in a forked child, which reports what the block returns through a pipe.
  def fork_child
    reader, writer = IO.pipe
    children << fork do
      reader.close
      writer.write(JSON.generate(yield))
      writer.close
    ensure
      exit!(0)
    end
    writer.close
    reader
  end

  def report(reader)
    reader.wait_readable(10) ? JSON.parse(reader.read) : "no report within 10 s"
  ensure
    reader.close
  end

  it "keeps polling on its own, with one polling thread, while the parent keeps polling too" do
    load_flags
    expect(new_checkout).to be(false)

    child = fork_child { {"new-checkout" => new_checkout_within(5), "polling threads" => polling_threads} }
    serve_new_flags

    expect(report(child)).to eq("new-checkout" => true, "polling threads" => 1)
    expect(new_checkout_within(5)).to be(true)
  end

  it "sends again a request the parent had in flight at the fork" do
    load_flags
    2.times { server.next_request }

    child = fork_child { {"new-checkout" => new_checkout_within(5)} }
    serve_new_flags

    expect(report(child)).to eq("new-checkout" => true)
  end

  it "waits out the server's back-off in a child forked during startup" do
    server.answer(429, {"Retry-After" => "30"})
    starter = Thread.new { api.set_provider_and_wait(provider) }
    starter.report_on_exception = false
    server.next_request
    sleep(0.3)

    child = fork_child { sleep(1.5) && {"polling threads" => polling_threads} }

    expect(report(child)).to eq("polling threads" => 1)
    expect(server.next_request(timeout: 0)).to be_nil
  end

  it "keeps one polling thread in a child forked from an event handler" do
    reports = Thread::Queue.new
    load_flags
    api.add_handler(OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED, ->(_) {
      reports << fork_child { sleep(0.5) && {"polling threads" => polling_threads} }
    })
    serve_new_flags

    expect(report(reports.pop(timeout: 10))).to eq("polling threads" => 1)
  end

  it "keeps polling in a child that daemonizes" do
    load_flags

    child = fork_child do
      Process.daemon(true, true)
      {"new-checkout" => new_checkout_within(5), "polling threads" => polling_threads}
    end
    serve_new_flags

    expect(report(child)).to eq("new-checkout" => true, "polling threads" => 1)
  end

  it "shuts down in a child that could not start polling again" do
    load_flags
    allow(provider.instance_variable_get(:@poller)).to receive(:spawn).and_raise(ThreadError, "can't create Thread")
    child = fork_child do
      api.shutdown
      {"status" => api.build_client.provider_status, "polling threads" => polling_threads}
    end

    expect(report(child)).to eq("status" => "NOT_READY", "polling threads" => 0)
  end

  it "does not poll when the provider was shut down before the fork" do
    load_flags
    api.shutdown
    sleep(0.3)
    nil while server.next_request(timeout: 0)

    child = fork_child { sleep(2.5) && {"polling threads" => polling_threads} }
    serve_new_flags

    expect(report(child)).to eq("polling threads" => 0)
    expect(server.next_request(timeout: 0)).to be_nil
  end
end
