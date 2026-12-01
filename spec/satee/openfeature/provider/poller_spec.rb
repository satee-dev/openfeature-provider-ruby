# frozen_string_literal: true

require "json"
require_relative "../../../support/virtual_clock"
require_relative "../../../support/fake_transport"
require_relative "../../../support/recording_logger"

RSpec.describe Satee::OpenFeature::Provider::Poller do
  let(:clock) { VirtualClock.new }
  let(:transport) { FakeTransport.new }
  let(:events) { [] }
  let(:revisions) { [] }
  let(:poll_interval) { 5 }
  let(:logger) { RecordingLogger.new }
  let(:poller) do
    described_class.new(
      transport:, clock:, poll_interval:,
      on_flags:,
      on_event:,
      log: Satee::OpenFeature::Provider::Log.new(logger, key_hint: "cHd6")
    )
  end
  let(:on_flags) { ->(flag_file) { revisions << flag_file.revision } }
  let(:on_event) { ->(event, details) { events << [event, details] } }

  after do
    next unless @starter

    poller.stop
    raise "start never returned" unless @starter.join(5)
  end

  def flag_file(revision, flags = {"new-checkout" => "on"})
    JSON.generate(
      "metadata" => {"revision" => revision},
      "flags" => flags.transform_values { |variant| {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => variant} }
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

    it "reports the keys a newer file changes" do
      load_flags
      transport.serve_file(flag_file(43, "new-checkout" => "off", "beta-banner" => "on"), etag: '"r43"')
      clock.advance(5)

      expect(events).to match([["PROVIDER_CONFIGURATION_CHANGED", {flags_changed: contain_exactly("new-checkout", "beta-banner")}]])
    end

    it "reports both recovery and changed keys when a stale poller gets a changed file" do
      load_flags
      transport.serve_status(500)
      clock.advance(80)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])

      transport.serve_file(flag_file(43, "new-checkout" => "off"), etag: '"r43"')
      clock.advance(5)
      expect(events).to contain_exactly(["PROVIDER_READY", {}], ["PROVIDER_CONFIGURATION_CHANGED", {flags_changed: ["new-checkout"]}])
    end

    it "stays ready through failed polls until the held flags are 80 s old, then turns stale" do
      load_flags
      transport.serve_status(500)
      clock.advance(79.999r)
      expect(events_since).to be_empty

      clock.advance(0.001r)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])
    end

    it "turns ready on the next success, and stale again only once the bound passes after it" do
      load_flags
      transport.serve_status(500)
      clock.advance(80)
      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_STALE", {}], ["PROVIDER_READY", {}]])

      transport.serve_status(500)
      clock.advance(79.999r)
      expect(events_since).to be_empty
      clock.advance(0.001r)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])
    end

    it "starts the age again on a 304 while ready" do
      load_flags
      transport.serve_status(500)
      clock.advance(5)
      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      transport.serve_status(500)

      clock.advance(79.999r)
      expect(events_since).to be_empty
      clock.advance(0.001r)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])
    end

    it "turns stale at the bound while waiting out a Retry-After, without a poll finishing" do
      load_flags
      transport.serve_status(503, retry_after: "3600")
      clock.advance(65)
      requests

      clock.advance(14.999r)
      expect(events_since).to be_empty
      clock.advance(0.001r)
      expect(events_since).to eq([["PROVIDER_STALE", {}]])
      expect(requests).to be_empty
    end

    it "does not turn stale when the bound passes in error" do
      load_flags
      transport.serve_status(500)
      clock.advance(5)
      transport.serve_status(404)
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])

      transport.serve_status(500)
      clock.advance(120)
      expect(events).to be_empty
    end

    it "counts a request with no response within 5 s as a failed poll, and polls again 5 s later" do
      load_flags
      transport.hang
      clock.advance(5)
      clock.advance(4.999r)

      expect(logger.lines).to be_empty
      clock.advance(0.001r)
      expect(logger.lines).to eq([[:debug, "Satee flag poll failed: no response within 5 s."]])

      clock.advance(5)
      expect(requests).to eq(['"r42"', '"r42"'])
    end

    it "ignores a response that arrives after its request was given up" do
      load_flags
      transport.hang
      clock.advance(10)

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

      transport.release_file(flag_file(43), etag: '"r43"')
      clock.settle
      expect(revisions).to eq([42])
      expect(events).to be_empty

      transport.release_file(flag_file(44), etag: '"r44"')
      clock.settle
      expect(revisions).to eq([42, 44])
      expect(events).to be_empty
    end

    it "counts a network error as a failed poll, and polls again a poll interval later" do
      load_flags
      transport.fail_with(Errno::ECONNREFUSED)
      clock.advance(5)
      expect(logger.lines).to eq([[:debug, "Satee flag poll failed: Errno::ECONNREFUSED."]])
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

    it "keeps the flags it holds and stays ready when a file has a lower revision" do
      load_flags
      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(5)

      expect(revisions).to eq([42])
      expect(events).to be_empty
    end

    it "keeps the flags it holds and stays ready when a file is broken" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)

      expect(revisions).to eq([42])
      expect(events).to be_empty
    end

    it "counts a rejected file as a failed poll, which does not hold off stale" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(80)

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
      clock.advance(80)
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

      it "keeps the file it held, and counts it as a failed poll" do
        load_flags
        transport.serve_file(flag_file(43), etag: '"r43"')
        clock.advance(5)
        expect(events).to be_empty
        clock.advance(75)
        expect(events).to eq([["PROVIDER_STALE", {}]])
        requests

        clock.advance(5)
        expect(requests).to eq(['"r42"'])
      end
    end

    context "when an event handler raises" do
      let(:on_event) { ->(event, details) { events << [event, details] && raise(ArgumentError, "handler failed") } }

      it "keeps polling" do
        load_flags
        transport.serve_file(flag_file(43, "new-checkout" => "off"), etag: '"r43"')
        clock.advance(5)
        transport.serve_file(flag_file(44), etag: '"r44"')
        clock.advance(5)

        expect(revisions).to eq([42, 43, 44])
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

      it "turns stale once the held flags are older than the bound, which grows with the poll interval" do
        load_flags
        transport.serve_status(500)
        clock.advance(194.999r)
        expect(events_since).to be_empty

        clock.advance(0.001r)
        expect(events_since).to eq([["PROVIDER_STALE", {}]])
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

  describe "a file served again after it was rejected" do
    def rejection_reason
      logger.lines.filter_map { |_, line| line[/\ASatee sent a flag file this provider cannot use: (.*)\. Keeping/, 1] }.last
    end

    it "is not read: the poll fails quietly with the reason it was rejected for" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      reason = rejection_reason
      seen = logger.lines.size

      clock.advance(5)
      expect(logger.lines.drop(seen)).to eq([[:debug, "Satee flag poll failed: the same file was rejected again: #{reason}."]])
      expect(events).to be_empty
    end

    it "keeps asking with the ETag of the file it holds" do
      load_flags
      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(10)

      expect(requests).to eq(['"r42"', '"r42"'])
    end

    it "is not read while network failures, timeouts, other statuses and 304s come in between" do
      load_flags
      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(5)
      reason = rejection_reason
      transport.serve_status(500)
      clock.advance(5)
      transport.fail_with(Errno::ECONNREFUSED)
      clock.advance(5)
      transport.hang
      clock.advance(10)
      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      seen = logger.lines.size

      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(5)
      expect(logger.lines.drop(seen)).to eq([[:debug, "Satee flag poll failed: the same file was rejected again: #{reason}."]])
    end

    it "is read when it has another ETag" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      transport.serve_file(flag_file(43), etag: '"r43"')
      clock.advance(5)

      expect(revisions).to eq([42, 43])
    end

    context "when the provider failed to take it" do
      let(:on_flags) { ->(flag_file) { (flag_file.revision > 42) ? raise(ArgumentError, "bad variant") : revisions << flag_file.revision } }

      it "is read again" do
        load_flags
        transport.serve_file(flag_file(43), etag: '"r43"')
        clock.advance(10)

        expect(logger.lines.count { |level, line| level == :error && line.include?("bad variant") }).to eq(2)
      end
    end
  end

  describe "logging" do
    def logs
      logger.take_categories
    end

    it "logs nothing while startup loads flags and polls succeed" do
      load_flags
      clock.advance(10)

      expect(logs).to be_empty
    end

    it "logs not-ready once when startup ends without a file, and recovered when one loads" do
      transport.serve_status(503)
      start
      clock.advance(10)
      expect(logs).to eq([[:error, "not-ready"]])

      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(logs).to eq([[:info, "recovered"]])
    end

    it "logs the key error, and not not-ready, when startup ends on a 404" do
      transport.serve_status(404)
      start
      expect(logs).to eq([[:error, "key-not-found"]])
    end

    it "logs the key error, and not not-ready, when startup ends on a 403" do
      transport.serve_status(403)
      start
      expect(logs).to eq([[:error, "request-refused"]])
    end

    it "logs a key error after not-ready, though the status stays in error" do
      transport.serve_status(503)
      start
      clock.advance(5)
      logs
      events_since

      transport.serve_status(404)
      clock.advance(5)
      expect(logs).to eq([[:error, "key-not-found"]])
      expect(events_since).to be_empty
    end

    it "logs stale once when the held flags pass the stale bound, and recovered on the next success" do
      load_flags
      transport.serve_status(500)
      clock.advance(160)
      expect(logs).to eq([[:warn, "stale"]])

      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(logs).to eq([[:info, "recovered"]])
    end

    it "logs each key error once until a different one arrives, whatever fails in between" do
      load_flags
      transport.serve_status(404)
      clock.advance(5)
      expect(logs).to eq([[:error, "key-not-found"]])

      clock.advance(60)
      transport.serve_status(503)
      clock.advance(60)
      transport.serve_status(404)
      clock.advance(5)
      expect(logs).to be_empty

      transport.serve_status(403)
      clock.advance(60)
      expect(logs).to eq([[:error, "request-refused"]])
      clock.advance(60)
      expect(logs).to be_empty

      transport.serve_status(404)
      clock.advance(60)
      expect(logs).to eq([[:error, "key-not-found"]])

      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(60)
      expect(logs).to eq([[:info, "recovered"]])

      transport.serve_status(403)
      clock.advance(5)
      expect(logs).to eq([[:error, "request-refused"]])
    end

    it "logs file-rejected once for the latest rejected file, whatever fails in between" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"]])
      clock.advance(5)
      expect(logs).to be_empty

      transport.serve_status(500)
      clock.advance(5)
      transport.fail_with(Errno::ECONNREFUSED)
      clock.advance(5)
      transport.hang
      clock.advance(10)
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      expect(logs).to be_empty

      transport.serve_status(404)
      clock.advance(5)
      expect(logs).to eq([[:error, "key-not-found"]])
      transport.serve_file("{", etag: '"broken"')
      clock.advance(60)
      expect(logs).to be_empty
    end

    it "logs file-rejected again for a file rejected before the latest one" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      transport.serve_file(flag_file(41), etag: '"r41"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"], [:warn, "file-rejected"]])

      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"]])
    end

    it "logs file-rejected again for the same ETag after a new file loads" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      transport.serve_file(flag_file(43), etag: '"r43"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"]])

      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"]])
    end

    it "logs file-rejected once for the same ETag across a 304 for the held file" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"]])

      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      expect(logs).to be_empty
    end

    it "logs file-rejected once for a file without an ETag rejected twice in a row for the same reason" do
      load_flags
      transport.serve_file("{", etag: nil)
      clock.advance(10)
      expect(logs).to eq([[:warn, "file-rejected"]])

      transport.serve_file("[]", etag: nil)
      clock.advance(5)
      transport.serve_file("{", etag: nil)
      clock.advance(5)
      expect(logs).to eq([[:warn, "file-rejected"], [:warn, "file-rejected"]])
    end

    it "logs file-rejected for a file without an ETag that fails for the reason a file with one did" do
      load_flags
      transport.serve_file("{", etag: '"broken"')
      clock.advance(5)
      transport.serve_file("{", etag: nil)
      clock.advance(5)

      expect(logs).to eq([[:warn, "file-rejected"], [:warn, "file-rejected"]])
    end

    it "logs file-rejected once for a file rejected on every try during startup" do
      transport.serve_file("[]", etag: '"broken"')
      start
      clock.advance(5)

      expect(transport.etags.size).to be > 1
      expect(logs).to eq([[:warn, "file-rejected"], [:error, "not-ready"]])
    end

    it "logs other failed polls only at debug, saying what failed" do
      load_flags
      transport.serve_status(500)
      clock.advance(5)
      transport.fail_with(Errno::ECONNREFUSED)
      clock.advance(5)
      transport.hang
      clock.advance(10)

      expect(logs).to be_empty
      expect(logger.lines.map(&:last)).to eq([
        "Satee flag poll failed: HTTP 500.",
        "Satee flag poll failed: Errno::ECONNREFUSED.",
        "Satee flag poll failed: no response within 5 s."
      ])
    end

    context "when the provider cannot take new flags" do
      let(:on_flags) { ->(flag_file) { (flag_file.revision > 42) ? raise(ArgumentError, "bad variant") : revisions << flag_file.revision } }

      it "logs it at error as a defect with its class and message, not as a rejected file" do
        load_flags
        transport.serve_file(flag_file(43), etag: '"r43"')
        clock.advance(5)

        expect(logger.lines).to eq([
          [:error, "The Satee provider failed while taking the flags, which is a defect in it: ArgumentError: bad variant. Please report it."]
        ])
      end
    end

    context "when the transport answers with something it never should" do
      it "logs it at error as a defect, and counts it as a failed poll" do
        load_flags
        transport.answer_with(:bogus)
        clock.advance(5)

        expect(logger.lines).to eq([
          [:error, "The Satee provider failed while requesting the flags, which is a defect in it: Symbol: not a transport result. Please report it."]
        ])
      end
    end

    context "when the transport reports a defect" do
      it "logs it at error with its class and message, and counts it as a failed poll" do
        load_flags
        transport.report_defect(NoMethodError.new("undefined method 'bytesize' for nil"))
        clock.advance(5)

        expect(logger.lines).to eq([
          [:error, "The Satee provider failed while requesting the flags, which is a defect in it: NoMethodError: undefined method 'bytesize' for nil. Please report it."]
        ])
      end
    end

    context "when an event handler raises" do
      let(:on_event) { ->(_event, _details) { raise ArgumentError, "no such flag: beta" } }

      it "logs it at warn, with the error's class and message" do
        load_flags

        expect(logger.lines).to eq([[:warn, "A Satee provider event handler raised ArgumentError: no such flag: beta"]])
      end
    end

    context "when the logger raises" do
      let(:logger) { Object.new.tap { |object| %i[debug info warn error].each { |level| object.define_singleton_method(level) { |_message| raise ArgumentError, "logger failed" } } } }

      it "keeps polling, and writes each line to standard error instead" do
        transport.serve_status(503)
        expect {
          start
          clock.advance(5)
          transport.serve_file(flag_file(42), etag: '"r42"')
          clock.advance(5)
        }.to output(/ERROR: Satee flags did not load.*\n.*INFO: Satee flags are current again\./m).to_stderr

        expect(revisions).to eq([42])
      end
    end
  end

  describe "a defect while polling" do
    let(:defect) { "The Satee provider failed while polling, which is a defect in it: NoMethodError: undefined method 'call' for nil. Please report it." }

    it "logs it at error, reports ERROR, and keeps polling on schedule until a poll succeeds" do
      load_flags
      transport.break_with(NoMethodError.new("undefined method 'call' for nil"))
      clock.advance(5)

      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])
      expect(logger.lines).to eq([[:error, defect]])

      transport.serve_file(flag_file(43), etag: '"r43"')
      clock.advance(5)

      expect(requests).to eq(['"r42"', '"r42"'])
      expect(events_since).to eq([["PROVIDER_READY", {}]])
      expect(revisions).to eq([42, 43])
    end

    it "does not turn stale when the bound passes in error" do
      load_flags
      transport.break_with(NoMethodError.new("undefined method 'call' for nil"))
      clock.advance(5)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])

      clock.advance(120)
      expect(events).to be_empty
    end

    it "retries every second during startup, and still ends startup on time" do
      transport.break_with(NoMethodError.new("undefined method 'call' for nil"))
      start

      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "PROVIDER_NOT_READY"}]])
      clock.advance(1)
      expect(requests).to eq([nil, nil])
      clock.advance(4)
      expect(released?).to be(true)
      expect(logger.lines.uniq).to eq([[:error, defect]])

      requests
      transport.serve_file(flag_file(42), etag: '"r42"')
      clock.advance(5)
      expect(requests).to eq([nil])
      expect(events_since.last).to eq(["PROVIDER_READY", {}])
    end
  end

  describe "an exception that ends polling" do
    it "reports ERROR and logs the class before it ends the thread, and leaves the exception to propagate" do
      load_flags
      transport.break_with(NotImplementedError.new("https://flags.example.test/v1/0123456789abcdef/flags.json"))
      thread = poller.instance_variable_get(:@thread)
      thread.report_on_exception = false

      expect { clock.advance(5) }.to raise_error(NotImplementedError)
      expect { thread.join(5) }.to raise_error(NotImplementedError)
      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])
      expect(logger.lines).to eq([[:error, "Satee polling stopped on NotImplementedError. Flags will not refresh in this process."]])
    end

    it "is not raised again by a stop" do
      load_flags
      transport.break_with(NotImplementedError.new)
      poller.instance_variable_get(:@thread).report_on_exception = false
      expect { clock.advance(5) }.to raise_error(NotImplementedError)

      expect { poller.stop }.not_to raise_error
    end

    it "is not reported once polling was stopped" do
      load_flags
      transport.break_with(NotImplementedError.new)
      thread = poller.instance_variable_get(:@thread)
      thread.report_on_exception = false
      poller.instance_variable_set(:@stopped, true)

      expect { clock.advance(5) }.to raise_error(NotImplementedError)
      expect { thread.join(5) }.to raise_error(NotImplementedError)
      expect(logger.lines).to be_empty
      expect(events_since).to be_empty
    end
  end

  describe "#restart_in_child" do
    it "reports ERROR and logs it when a forked child cannot start polling" do
      load_flags
      allow(Thread).to receive(:new).and_raise(ThreadError, "can't create Thread")
      poller.restart_in_child

      expect(events_since).to eq([["PROVIDER_ERROR", {error_code: "GENERAL"}]])
      expect(logger.lines.last).to eq([:error, "Satee flags will not refresh in this forked process: polling could not restart (ThreadError: can't create Thread)."])
    end
  end

  describe "Retry-After" do
    def poll_with(status, retry_after)
      load_flags
      transport.serve_status(status, retry_after:)
      clock.advance(5)
      requests
      transport.serve_file(flag_file(42), etag: '"r42"')
    end

    def next_request_after(seconds)
      clock.advance(seconds - 0.001r)
      expect(requests).to be_empty
      clock.advance(0.001r)
      expect(requests.size).to eq(1)
    end

    it "delays the next poll by the seconds a 429 asks for" do
      poll_with(429, "20")
      next_request_after(20)
    end

    it "delays the next poll until the date a 503 asks for" do
      load_flags
      clock.advance(4)
      transport.serve_status(503, retry_after: (clock.wall_now + 1 + 30).httpdate)
      clock.advance(1)
      requests
      transport.serve_file(flag_file(42), etag: '"r42"')
      next_request_after(30)
    end

    context "when the logger takes a while" do
      let(:logger) do
        wall = clock
        RecordingLogger.new.tap do |slow|
          slow.define_singleton_method(:debug) do |message|
            wall.skew_wall(10)
            super(message)
          end
        end
      end

      it "measures the date from when the response finished" do
        load_flags
        clock.advance(4)
        transport.serve_status(503, retry_after: (clock.wall_now + 1 + 30).httpdate)
        clock.advance(1)
        requests
        transport.serve_file(flag_file(42), etag: '"r42"')
        next_request_after(30)
      end
    end

    it "never waits longer than the key-error interval" do
      poll_with(503, "3600")
      next_request_after(60)
    end

    it "applies only to the next poll" do
      poll_with(429, "20")
      clock.advance(20)
      requests
      next_request_after(5)
    end

    ["2", "0", "soon", "20.5", "1e2", "30s", "20abc", "+30", "-5", "2026-11-30T00:00:30Z", "",
      "Mon, 30 Nov 2026 25:00:00 GMT", "mon, 30 nov 2026 00:00:30 gmt"].each do |value|
      it "keeps the poll interval when a 429 asks for #{value.inspect}" do
        poll_with(429, value)
        next_request_after(5)
      end
    end

    ["soon", "Mon, 30 Nov 2026 25:00:00 GMT"].each do |value|
      it "logs at debug that it ignored #{value.inspect}" do
        poll_with(429, value)

        expect(logger.lines.first).to eq([:debug, "Satee ignored a Retry-After that is neither seconds nor an HTTP date: #{value.inspect}."])
      end
    end

    it "is not read on a 500" do
      poll_with(500, "20")
      next_request_after(5)
    end

    it "delays a startup retry" do
      transport.serve_status(429, retry_after: "3")
      start
      requests
      next_request_after(3)
    end

    it "sends no startup retry past the startup wait, and delays the first poll instead" do
      transport.serve_status(503, retry_after: "20")
      start
      requests
      clock.advance(5)
      expect(released?).to be(true)
      next_request_after(15)
    end
  end

  describe "#stop" do
    it "is safe before start, and keeps a later start from polling" do
      poller.stop
      poller.start

      expect(requests).to be_empty
    end

    it "releases a start still waiting on startup" do
      transport.hang
      start
      poller.stop

      expect(@starter.join(1)).not_to be_nil
    end

    it "keeps a forked child from polling, even when the fork came before the poller stopped being tracked" do
      transport.serve_file(flag_file(42), etag: '"r42"')
      start
      poller.stop
      poller.restart_in_child

      expect(Thread.list.count { |thread| thread.name == "satee-flags" && thread.alive? }).to eq(0)
    end
  end
end
