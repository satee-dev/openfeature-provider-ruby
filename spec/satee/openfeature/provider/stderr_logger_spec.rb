# frozen_string_literal: true

RSpec.describe Satee::OpenFeature::Provider::StderrLogger do
  subject(:logger) { described_class.new }

  it "writes info, warn and error lines to standard error" do
    expect {
      logger.info("one")
      logger.warn("two")
      logger.error("three")
    }.to output("satee-openfeature INFO: one\nsatee-openfeature WARN: two\nsatee-openfeature ERROR: three\n").to_stderr
  end

  it "discards debug lines" do
    expect { logger.debug("noise") }.not_to output.to_stderr
  end
end
