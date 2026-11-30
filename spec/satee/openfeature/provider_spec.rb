# frozen_string_literal: true

RSpec.describe Satee::OpenFeature::Provider do
  let(:valid_key) { "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6" }

  it "eager-loads every file under its namespace" do
    expect { Zeitwerk::Loader.eager_load_namespace(described_class) }.not_to raise_error
  end

  it "has a version" do
    expect(described_class::VERSION).to match(/\A\d+\.\d+\.\d+\z/)
  end

  describe "configuration" do
    around do |example|
      saved = ENV.fetch("SATEE_SDK_KEY", nil)
      example.run
    ensure
      ENV["SATEE_SDK_KEY"] = saved
    end

    malformed = "Satee SDK key must be satee_server_ followed by 24 base58 characters. Check SATEE_SDK_KEY."

    def refuse(message, **options)
      expect { described_class.new(**options) }.to raise_error(described_class::ConfigurationError, message)
    end

    it "reads the key from SATEE_SDK_KEY by default" do
      ENV["SATEE_SDK_KEY"] = valid_key

      expect { described_class.new }.not_to raise_error
    end

    it "accepts a key passed directly" do
      ENV.delete("SATEE_SDK_KEY")

      expect { described_class.new(sdk_key: valid_key) }.not_to raise_error
    end

    it "prefers a key passed directly over SATEE_SDK_KEY" do
      ENV["SATEE_SDK_KEY"] = "satee_client_7Rq2mXv9KpL4nTz8WbY3cHd6"

      expect { described_class.new(sdk_key: valid_key) }.not_to raise_error
    end

    it "refuses a missing key, naming SATEE_SDK_KEY" do
      ENV.delete("SATEE_SDK_KEY")

      refuse("Satee SDK key is missing. Set SATEE_SDK_KEY or pass the sdk_key: option.")
    end

    it "refuses an empty key as missing" do
      ENV["SATEE_SDK_KEY"] = ""

      refuse(/\ASatee SDK key is missing\./)
    end

    it "refuses a browser key with its own message" do
      refuse("Satee SDK key is a browser key (satee_client_). Set SATEE_SDK_KEY to the server key (satee_server_).",
        sdk_key: "satee_client_7Rq2mXv9KpL4nTz8WbY3cHd6")
    end

    it "refuses a key with another prefix" do
      refuse("Satee SDK key must start with satee_server_. Check SATEE_SDK_KEY.",
        sdk_key: "acme_server_7Rq2mXv9KpL4nTz8WbY3cHd6")
    end

    {
      "too short" => "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd",
      "too long" => "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6A",
      "a character outside base58" => "satee_server_0Rq2mXv9KpL4nTz8WbY3cHd6",
      "surrounding whitespace" => "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6\n",
      "no body" => "satee_server_",
      "invalid bytes" => "satee_server_7Rq2mXv9KpL4nTz8WbY3cH\xFF".b.force_encoding(Encoding::UTF_8),
      "an encoding that is not ASCII-compatible" => "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6".encode(Encoding::UTF_16LE),
      "a value that is not a string" => 42
    }.each do |description, key|
      it "refuses a key with #{description}" do
        refuse(malformed, sdk_key: key)
      end
    end

    it "never puts the key in an error message" do
      %w[satee_client_ satee_server_ satee_xserver_].each do |prefix|
        expect { described_class.new(sdk_key: "#{prefix}7Rq2mXv9KpL4nTz8WbY3cH") }
          .to raise_error(described_class::ConfigurationError) { |error| expect(error.message).not_to include("7Rq2") }
      end
    end

    it "keeps the key out of the provider's inspect" do
      expect(described_class.new(sdk_key: valid_key).inspect).not_to include("7Rq2mXv9KpL4nTz8WbY3cHd6")
    end
  end
end
