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

  it "keeps a logger that raises from reaching the caller" do
    failing = Object.new.tap { |object| object.define_singleton_method(:warn) { |_message| raise "logger failed" } }

    expect { described_class.new(failing, key_hint: "cHd6").stale }.not_to raise_error
  end
end
