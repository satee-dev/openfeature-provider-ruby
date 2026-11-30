# frozen_string_literal: true

require "yaml"

RSpec.describe Satee::OpenFeature::Provider::SdkKey do
  let(:body) { "7Rq2mXv9KpL4nTz8WbY3cHd6" }
  let(:key) { described_class.new("satee_server_#{body}") }

  def reveals_key?(text)
    text.include?(body) || text.include?(key.path_id)
  end

  it "derives the path ID from the key body after the satee_server_ prefix" do
    expect(key.path_id).to eq("b0c0c965477220edb232a9cabcfb54fc")
  end

  it "hints at the key by its last four characters" do
    expect(key.hint).to eq("cHd6")
  end

  it "keeps the key out of inspect and to_s" do
    expect([key.inspect, key.to_s]).to all(satisfy { |text| !reveals_key?(text) })
  end

  it "keeps the key out of YAML, for itself and for the provider holding it" do
    provider = Satee::OpenFeature::Provider.new(sdk_key: "satee_server_#{body}")

    expect([YAML.dump(key), YAML.dump(provider)]).to all(satisfy { |text| !reveals_key?(text) })
  end

  it "refuses to be marshaled" do
    expect { Marshal.dump(key) }.to raise_error(TypeError)
  end
end
