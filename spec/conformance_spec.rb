# frozen_string_literal: true

require "json"
require "open_feature/sdk/isolated"
require_relative "support/virtual_clock"
require_relative "support/fake_transport"
require_relative "support/recording_logger"

RSpec.describe "Satee provider conformance suite" do
  suite = File.expand_path("conformance", __dir__)
  read = ->(path) { JSON.parse(File.read(File.join(suite, path))) }

  describe "key vectors" do
    around do |example|
      saved = ENV.fetch("SATEE_SDK_KEY", nil)
      example.run
    ensure
      ENV["SATEE_SDK_KEY"] = saved
    end

    read.call("vectors/keys.json").fetch("vectors").each do |vector|
      it vector.fetch("id") do
        vector.key?("env") ? ENV["SATEE_SDK_KEY"] = vector["env"] : ENV.delete("SATEE_SDK_KEY")
        options = vector.key?("option") ? {sdk_key: vector["option"]} : {}
        create = -> { Satee::OpenFeature::Provider.new(**options) }
        expected = vector.fetch("expect")

        if expected.fetch("outcome") == "accepted"
          path_id = create.call.instance_variable_get(:@sdk_key).path_id
          expect("/v1/#{path_id}/flags.json").to eq(expected.fetch("path"))
        else
          categories = expected.fetch("errors").map { |name| name.tr("-", "_").to_sym }
          expect(&create).to raise_error(Satee::OpenFeature::Provider::ConfigurationError) { |error|
            expect(categories).to include(error.category)
          }
        end
      end
    end
  end

  describe "path ID vectors" do
    read.call("vectors/path-ids.json").fetch("vectors").each do |vector|
      it "derives #{vector.fetch("pathId")}" do
        key = Satee::OpenFeature::Provider::SdkKey.new("satee_server_#{vector.fetch("body")}")

        expect(key.path_id).to eq(vector.fetch("pathId"))
      end
    end
  end

  describe "flag file fixtures" do
    manifest = read.call("fixtures/flag-files/manifest.json")
    fixture = ->(path) { File.read(File.join(suite, "fixtures/flag-files", path)) }

    let(:api) { OpenFeature::SDK::Isolated.create_api }
    let(:client) { api.build_client }
    let(:provider) do
      Satee::OpenFeature::Provider.new(sdk_key: "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", logger: RecordingLogger.new, clock: VirtualClock.new, transport:)
    end
    let(:transport) { FakeTransport.new.tap { |fake| fake.serve_status(404) } }

    before { api.set_provider_and_wait(provider) }
    after { api.shutdown }

    def hold(json)
      provider.send(:replace_flags, Satee::OpenFeature::Provider::FlagFile.parse(json))
    end

    manifest.fetch("fixtures").each do |entry|
      if entry.fetch("expect") == "accepted"
        it "accepts #{entry.fetch("file")} and serves its flags" do
          hold(fixture.call(manifest.fetch("base")))
          hold(fixture.call(entry.fetch("file")))

          entry.fetch("flags").each do |key, evaluation|
            if evaluation.fetch("reason") == "DISABLED"
              [true, false].each do |default_value|
                expect(client.fetch_boolean_details(flag_key: key, default_value:))
                  .to have_attributes(value: default_value, variant: nil, reason: "DISABLED", error_code: nil)
              end
              expect(client.fetch_string_details(flag_key: key, default_value: "default"))
                .to have_attributes(value: "default", reason: "DISABLED", error_code: nil)
            else
              expect(client.fetch_boolean_details(flag_key: key, default_value: !evaluation.fetch("value")))
                .to have_attributes(evaluation.transform_keys(&:to_sym).merge(error_code: nil))
            end
          end
          entry.fetch("absent").each do |key|
            expect(client.fetch_boolean_details(flag_key: key, default_value: true))
              .to have_attributes(value: true, reason: "ERROR", error_code: "FLAG_NOT_FOUND")
          end
        end
      else
        it "rejects #{entry.fetch("file")} (#{entry.fetch("rule")}): #{entry.fetch("why")}" do
          expect { Satee::OpenFeature::Provider::FlagFile.parse(fixture.call(entry.fetch("file"))) }
            .to raise_error(Satee::OpenFeature::Provider::InvalidFlagFile)
        end
      end
    end
  end
end
