# frozen_string_literal: true

RSpec.describe Satee::OpenFeature::Provider::Defect do
  it "keeps the error's class and its message, with the given texts hidden" do
    defect = described_class.from(TypeError.new("no implicit conversion of https://x.test/v1/abc"), hiding: {"https://x.test/v1/abc" => "[URL]"})

    expect(defect).to eq(described_class.new(error_class: TypeError, message: "no implicit conversion of [URL]"))
  end

  it "keeps only the class of an error whose message raises" do
    error = TypeError.new.tap { |object| object.define_singleton_method(:message) { raise "no message" } }

    expect(described_class.from(error)).to eq(described_class.new(error_class: TypeError, message: "(its message could not be shown)"))
  end
end
