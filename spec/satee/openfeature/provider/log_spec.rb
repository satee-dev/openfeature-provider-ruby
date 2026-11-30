# frozen_string_literal: true

require_relative "../../../support/recording_logger"

RSpec.describe Satee::OpenFeature::Provider::Log do
  let(:logger) { RecordingLogger.new }
  let(:log) { described_class.new(logger, key_hint: "cHd6") }

  it "names the key by its last four characters on a key error" do
    log.key_not_found
    log.request_refused

    expect(logger.lines.map(&:last)).to all(include("ending in cHd6"))
  end

  context "when the logger raises" do
    let(:logger) { Object.new.tap { |object| object.define_singleton_method(:warn) { |_message| raise ArgumentError, "logger failed" } } }

    it "writes the line to standard error instead, without the logger's message" do
      expect { log.stale }.to output(
        "satee-openfeature WARN: Satee flags could not be refreshed. Serving the flags last loaded. (the logger raised ArgumentError)\n"
      ).to_stderr
    end

    it "does not catch an error that is not a StandardError" do
      logger.define_singleton_method(:warn) { |_message| raise NotImplementedError }

      expect { log.stale }.to raise_error(NotImplementedError)
    end
  end

  context "when standard error is closed too" do
    let(:logger) { Object.new.tap { |object| object.define_singleton_method(:warn) { |_message| raise ArgumentError } } }

    it "keeps the failure from reaching the caller" do
      stderr = $stderr
      $stderr = StringIO.new.tap(&:close)
      expect { log.stale }.not_to raise_error
    ensure
      $stderr = stderr
    end
  end

  it "names only the class of an error whose message raises" do
    error = ArgumentError.new.tap { |object| object.define_singleton_method(:message) { raise "no message" } }
    log.handler_failed(error)

    expect(logger.lines).to eq([[:warn, "A Satee provider event handler raised ArgumentError (its message raised)"]])
  end

  it "logs a failed restart in a forked child at error, with the error's class and message" do
    log.restart_failed(ThreadError.new("can't create Thread: Resource temporarily unavailable"))

    expect(logger.lines).to eq([[:error, "Satee flags will not refresh in this forked process: polling could not restart (ThreadError: can't create Thread: Resource temporarily unavailable)."]])
  end
end
