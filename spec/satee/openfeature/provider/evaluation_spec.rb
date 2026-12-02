# frozen_string_literal: true

require "json"
require "open_feature/sdk/isolated"
require_relative "../../../support/virtual_clock"
require_relative "../../../support/fake_transport"
require_relative "../../../support/recording_logger"

RSpec.describe Satee::OpenFeature::Provider, "evaluation" do
  subject(:client) { api.build_client }

  let(:api) { OpenFeature::SDK::Isolated.create_api }
  let(:provider) { described_class.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", logger: RecordingLogger.new, clock: VirtualClock.new, transport:) }
  let(:transport) { FakeTransport.new.tap { |fake| fake.serve_status(404) } }

  before { api.set_provider_and_wait(provider) }
  after { api.shutdown }

  def hold(flags, revision = 1)
    file = Satee::OpenFeature::Provider::FlagFile.parse(
      JSON.generate("metadata" => {"revision" => revision}, "flags" => flags)
    )
    provider.send(:replace_flags, file)
  end

  def flag(default_variant, state: "ENABLED")
    {"state" => state, "variants" => {"on" => true, "off" => false}, "defaultVariant" => default_variant}
  end

  it "names itself Satee" do
    expect(api.provider_metadata.name).to eq("Satee")
  end

  it "returns the value of a flag's default variant" do
    hold("new-checkout" => flag("on"), "beta-banner" => flag("off"))

    expect(client.fetch_boolean_details(flag_key: "new-checkout", default_value: false))
      .to have_attributes(value: true, variant: "on", reason: "STATIC", error_code: nil)
    expect(client.fetch_boolean_details(flag_key: "beta-banner", default_value: true))
      .to have_attributes(value: false, variant: "off", reason: "STATIC", error_code: nil)
  end

  it "serves the caller's default with PROVIDER_NOT_READY before any flags are held" do
    expect(client.fetch_boolean_details(flag_key: "new-checkout", default_value: true))
      .to have_attributes(value: true, variant: nil, reason: "ERROR", error_code: "PROVIDER_NOT_READY")
  end

  it "serves the caller's default with FLAG_NOT_FOUND for a flag that is not held" do
    hold({})

    expect(client.fetch_boolean_details(flag_key: "new-checkout", default_value: true))
      .to have_attributes(value: true, variant: nil, reason: "ERROR", error_code: "FLAG_NOT_FOUND")
  end

  it "serves the caller's default with the reason DISABLED for a disabled flag, whatever the type" do
    hold("new-checkout" => flag("on", state: "DISABLED"))

    expect(client.fetch_boolean_details(flag_key: "new-checkout", default_value: false))
      .to have_attributes(value: false, variant: nil, reason: "DISABLED", error_code: nil)
    expect(client.fetch_string_details(flag_key: "new-checkout", default_value: "fallback"))
      .to have_attributes(value: "fallback", variant: nil, reason: "DISABLED", error_code: nil)
  end

  {string: "fallback", number: 2, integer: 5, float: 0.5, object: {"limit" => 3}}.each do |type, default_value|
    it "serves the caller's default with TYPE_MISMATCH when a flag is read as #{type}" do
      hold("new-checkout" => flag("on"))

      expect(client.public_send(:"fetch_#{type}_details", flag_key: "new-checkout", default_value:))
        .to have_attributes(value: default_value, variant: nil, reason: "ERROR", error_code: "TYPE_MISMATCH",
          error_message: %(Flag "new-checkout" is a boolean, not #{type}))
    end
  end

  describe "a rolled-out flag" do
    # rollout-4 puts user-00040 in bucket 0, user-00062 in bucket 10 and user-00085 in bucket 99, in every provider.
    def rollout(share, state: "ENABLED")
      flag("off", state:).merge("targeting" => {"fractional" => [["on", share], ["off", 100 - share]]})
    end

    def details(targeting_key, default_value: false, flag_key: "rollout-4")
      client.fetch_boolean_details(flag_key:, default_value:,
        evaluation_context: OpenFeature::SDK::EvaluationContext.new(targeting_key:))
    end

    it "is on for a targeting key whose bucket is below the share, and off otherwise" do
      hold("rollout-4" => rollout(10))

      expect(details("user-00040")).to have_attributes(value: true, variant: "on", reason: "TARGETING_MATCH", error_code: nil)
      expect(details("user-00062", default_value: true))
        .to have_attributes(value: false, variant: "off", reason: "TARGETING_MATCH", error_code: nil)
    end

    it "keeps a key on when the share is raised, and adds more" do
      hold("rollout-4" => rollout(10))
      at_ten = %w[user-00040 user-00062 user-00085].map { |key| details(key).value }
      hold({"rollout-4" => rollout(50)}, 2)
      at_fifty = %w[user-00040 user-00062 user-00085].map { |key| details(key).value }

      expect([at_ten, at_fifty]).to eq([[true, false, false], [true, true, false]])
    end

    it "buckets a key held in another encoding by its text" do
      hold("rollout-4" => rollout(50))

      expect(details("user-00040".encode(Encoding::UTF_16LE)).variant).to eq("on")
    end

    {
      "no evaluation context" => :none,
      "no targeting key" => nil,
      "an empty targeting key" => "",
      "a numeric targeting key" => 40,
      "a targeting key that is not valid UTF-8" => "user-\xff"
    }.each do |description, targeting_key|
      it "is off with the reason DEFAULT and no error for #{description}, whatever the caller's default" do
        hold("rollout-4" => rollout(100))

        result = if targeting_key == :none
          client.fetch_boolean_details(flag_key: "rollout-4", default_value: true)
        else
          details(targeting_key, default_value: true)
        end
        expect(result).to have_attributes(value: false, variant: "off", reason: "DEFAULT", error_code: nil)
      end
    end

    it "serves the caller's default with the reason DISABLED when disabled" do
      hold("rollout-4" => rollout(100, state: "DISABLED"))

      expect(details("user-00040", default_value: false)).to have_attributes(value: false, variant: nil, reason: "DISABLED", error_code: nil)
    end

    it "serves the caller's default with TYPE_MISMATCH when read as another type" do
      hold("rollout-4" => rollout(100))

      expect(client.fetch_string_details(flag_key: "rollout-4", default_value: "fallback",
        evaluation_context: OpenFeature::SDK::EvaluationContext.new(targeting_key: "user-00040")))
        .to have_attributes(value: "fallback", reason: "ERROR", error_code: "TYPE_MISMATCH")
    end
  end

  it "serves the newly held flags after they are replaced" do
    hold("new-checkout" => flag("off"))
    hold({"new-checkout" => flag("on")}, 2)

    expect(client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)).to be(true)
  end
end
