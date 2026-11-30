# frozen_string_literal: true

require "json"
require_relative "../../../support/virtual_clock"
require_relative "../../../support/fake_transport"

RSpec.describe Satee::OpenFeature::Provider::Poller do
  let(:clock) { VirtualClock.new }
  let(:transport) { FakeTransport.new }
  let(:events) { [] }
  let(:revisions) { [] }
  let(:poll_interval) { 5 }
  let(:poller) do
    described_class.new(
      transport:, clock:, poll_interval:,
      on_flags:,
      on_event:
    )
  end
  let(:on_flags) { ->(flag_file) { revisions << flag_file.revision } }
  let(:on_event) { ->(event, details) { events << [event, details] } }

  after do
    next unless @starter

    poller.stop
    raise "start never returned" unless @starter.join(5)
  end

  def flag_file(revision)
    JSON.generate(
      "metadata" => {"revision" => revision},
      "flags" => {"new-checkout" => {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => "on"}}
    )
  end

  def start
    @starter = Thread.new { poller.start }
    clock.settle(expect_mailbox: true)
  end

  def released?
    !@starter.join(5).nil?
  end

  def still_blocked?
    @starter.join(0.1).nil?
  end

  # Each call returns the requests sent since the last one.
  def requests
    sent = transport.etags.dup
    transport.etags.clear
    sent
  end

  def events_since
    events.dup.tap { events.clear }
  end

  def load_flags
    transport.serve_file(flag_file(42), etag: '"r42"')
    start
    requests
    events_since
  end

  describe "startup" do
    it "ends as soon as a file is accepted, which leaves the poller ready" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      start

      expect(released?).to be(true)
      expect(requests).to eq([nil])
      expect(revisions).to eq([42])
      expect(events).to eq([["PROVIDER_READY", {}]])
    end

    it "retries a failed request once a second, then ends without a file after 5 s and polls on" do
      transport.serve_status(503)
      start
      clock.advance(4.999r)

      expect(requests).to eq([nil] * 5)
      expect(still_blocked?).to be(true)

      clock.advance(0.001r)
      expect(released?).to be(true)
      expect(events).to eq([["PROVIDER_ERROR", {error_code: "PROVIDER_NOT_READY"}]])
    end

    it "schedules the first poll after a startup without a file from the last request that finished" do
      transport.hang
      start
      clock.advance(0.5r)
      transport.serve_status(503)
      transport.release_status(503)
      clock.advance(4.5r)

      expect(released?).to be(true)
      expect(requests).to eq([nil] * 5)

      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(4.499r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests).to eq([nil])
      expect(events.last).to eq(["PROVIDER_READY", {}])
    end

    it "ends at once on a refused key, and polls again only after the key-error interval" do
      transport.serve_status(404)
      start

      expect(released?).to be(true)
      expect(events).to eq([["PROVIDER_ERROR", {error_code: "PROVIDER_NOT_READY"}]])
      requests

      clock.advance(59.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests).to eq([nil])
    end

    it "stays in error without a new event on a refused key after a failed startup" do
      transport.serve_status(503)
      start
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "PROVIDER_NOT_READY"}]])
      requests

      transport.serve_status(404)
      clock.advance(5)
      expect(requests.size).to eq(1)
      expect(events).to be_empty
    end

    it "lets a request still in flight at the end of startup take the place of the first poll" do
      transport.serve_status(503)
      start
      transport.hang
      clock.advance(5)

      expect(released?).to be(true)
      expect(requests).to eq([nil, nil])

      clock.advance(5.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests).to eq([nil])
    end
  end

  describe "polling" do
    it "asks with the held file's ETag every poll interval, and a 304 changes nothing" do
      load_flags
      transport.serve_file(flag_file(42), etag: '"r42"')

      clock.advance(4.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests).to eq(['"r42"'])
      expect(events).to be_empty
      expect(revisions).to eq([42])
    end

    it "replaces the flags with a newer file and asks with its ETag from then on" do
      load_flags
      transport.serve_file(flag_file(43), etag: '"r43"')
      clock.advance(5)
      clock.advance(5)

      expect(revisions).to eq([42, 43])
      expect(requests).to eq(['"r42"', '"r43"'])
    end

    it "turns stale on the first failed poll, and ready again on the next success" do
      load_flags
      transport.serve_status(500)
      clock.advance(5)
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])

      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_READY", {}]])
    end

    it "counts a request with no response within 5 s as a failed poll, and polls again 5 s later" do
      load_flags
      transport.hang
      clock.advance(5)
      clock.advance(4.999r)

      expect(events).to be_empty
      clock.advance(0.001r)
      expect(events).to eq([["PROVIDER_STALE", {}]])

      clock.advance(5)
      expect(requests).to eq(['"r42"', '"r42"'])
    end

    it "ignores a response that arrives after its request was given up" do
      load_flags
      transport.hang
      clock.advance(10)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])

      clock.advance(2)
      transport.release_file(flag_file(43), etag: '"r43"')
      clock.settle
      expect(revisions).to eq([42])
      expect(events).to be_empty

      requests
      clock.advance(3)
      expect(requests).to eq(['"r42"'])
    end

    it "ignores a late response that arrives while a newer request is in flight, and applies the newer one" do
      load_flags
      transport.hang
      clock.advance(15)
      clock.advance(1)
      events_since

      transport.release_file(flag_file(43), etag: '"r43"')
      clock.settle
      expect(revisions).to eq([42])
      expect(events).to be_empty

      transport.release_file(flag_file(44), etag: '"r44"')
      clock.settle
      expect(revisions).to eq([42, 44])
      expect(events).to eq([["PROVIDER_READY", {}]])
    end

    it "counts a network error as a failed poll, and polls again a poll interval later" do
      load_flags
      transport.fail_with(Errno::ECONNREFUSED)
      clock.advance(5)
      expect(events).to eq([["PROVIDER_STALE", {}]])
      expect(revisions).to eq([42])
      requests

      clock.advance(4.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests.size).to eq(1)
    end

    it "accepts a file with the revision it holds, and asks with its ETag from then on" do
      load_flags
      transport.serve_file(flag_file(42), etag: '"r42b"')
      clock.advance(5)
      clock.advance(5)

      expect(revisions).to eq([42, 42])
      expect(events).to be_empty
      expect(requests).to eq(['"r42"', '"r42b"'])
    end

    it "keeps the flags it holds and turns stale when a file has a lower revision" do
      load_flags
      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(5)

      expect(revisions).to eq([42])
      expect(events).to eq([["PROVIDER_STALE", {}]])
    end

    it "keeps the flags it holds and turns stale when a file is broken" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)

      expect(revisions).to eq([42])
      expect(events).to eq([["PROVIDER_STALE", {}]])
    end

    it "reports an error with held flags on a refused key, and backs off to the key-error interval" do
      load_flags
      transport.serve_status(403)
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])
      requests

      clock.advance(59.999r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests).to eq(['"r42"'])
      expect(events).to be_empty
    end

    it "reports an error from stale on a refused key, and stays in error through later failures" do
      load_flags
      transport.serve_status(500)
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])

      transport.serve_status(404)
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])

      transport.serve_status(500)
      clock.advance(60)
      expect(events).to be_empty
    end

    context "when the provider cannot take new flags" do
      let(:on_flags) { ->(flag_file) { (flag_file.revision > 42) ? raise("cannot take flags") : revisions << flag_file.revision } }

      it "keeps the file it held and turns stale" do
        load_flags
        transport.serve_file(flag_file(43), etag: '"r43"')
        clock.advance(5)
        expect(events).to eq([["PROVIDER_STALE", {}]])

        clock.advance(5)
        expect(requests).to eq(['"r42"', '"r42"'])
      end
    end

    context "when an event handler raises" do
      let(:on_event) { ->(event, details) { events << [event, details] && raise("handler failed") } }

      it "keeps polling" do
        load_flags
        transport.serve_file(flag_file(43), etag: '"r43"')
        clock.advance(5)

        expect(revisions).to eq([42, 43])
      end
    end

    context "with a poll interval longer than the key-error interval" do
      let(:poll_interval) { 90 }

      it "backs off to the poll interval on a refused key at startup" do
        transport.serve_status(404)
        start
        requests

        clock.advance(89.999r)
        expect(requests).to be_empty
        clock.advance(0.001r)
        expect(requests.size).to eq(1)
      end

      it "backs off to the poll interval on a refused key" do
        load_flags
        transport.serve_status(404)
        clock.advance(90)
        requests

        clock.advance(89.999r)
        expect(requests).to be_empty
        clock.advance(0.001r)
        expect(requests.size).to eq(1)
      end
    end
  end

  describe "#stop" do
    it "releases a start still waiting on startup" do
      transport.hang
      start
      poller.stop

      expect(@starter.join(1)).not_to be_nil
    end
  end
end
