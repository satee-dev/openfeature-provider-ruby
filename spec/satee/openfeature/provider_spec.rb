# frozen_string_literal: true

RSpec.describe Satee::OpenFeature::Provider do
  it "eager-loads every file under its namespace" do
    expect { Zeitwerk::Loader.eager_load_namespace(described_class) }.not_to raise_error
  end

  it "has a version" do
    expect(described_class::VERSION).to match(/\A\d+\.\d+\.\d+\z/)
  end
end
