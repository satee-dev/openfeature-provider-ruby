# frozen_string_literal: true

require_relative "support/conformance_steps"

RSpec.describe "Satee provider conformance suite" do
  include ConformanceSteps

  around do |example|
    saved = ENV.fetch("SATEE_SDK_KEY", nil)
    ENV.delete("SATEE_SDK_KEY")
    example.run
  ensure
    saved ? ENV["SATEE_SDK_KEY"] = saved : ENV.delete("SATEE_SDK_KEY")
  end

  # Declared first so it runs last, after shutdown has logged whatever it logs.
  after { expect_no_leaks(@leak_keys) if @leak_keys && ConformanceSteps.missing(["logs"]).empty? }
  after { conformance_api.shutdown }

  it "declares only capabilities the suite defines" do
    expect(ConformanceSteps::CAPABILITIES - ConformanceSteps.read("capabilities.json").fetch("capabilities").keys).to be_empty
  end

  describe "key vectors" do
    ConformanceSteps.read("vectors/keys.json").fetch("vectors").each do |vector|
      it vector.fetch("id") do
        ENV["SATEE_SDK_KEY"] = vector["env"] if vector.key?("env")
        expected = vector.fetch("expect")
        @leak_keys = vector.values_at("env", "option").compact

        if expected.fetch("outcome") == "accepted"
          run_step({"step" => "serve", "status" => 404})
          run_step({"step" => "start"}, sdk_key: vector["option"])

          expect(requests_since.first).to include(path: expected.fetch("path"), query: nil)
        else
          options = vector.key?("option") ? {sdk_key: vector["option"]} : {}
          categories = expected.fetch("errors").map { |name| name.tr("-", "_").to_sym }
          expect { create_provider(**options) }.to raise_error(Satee::OpenFeature::Provider::ConfigurationError) { |error|
            expect(categories).to include(error.category)
          }
          expect(transport.etags).to be_empty
        end
      end
    end
  end

  describe "path ID vectors" do
    ConformanceSteps.read("vectors/path-ids.json").fetch("vectors").each do |vector|
      it "derives #{vector.fetch("pathId")}" do
        sdk_key = Satee::OpenFeature::Provider::SdkKey.new("satee_server_#{vector.fetch("body")}")

        expect(sdk_key.path_id).to eq(vector.fetch("pathId"))
      end
    end
  end

  describe "flag file fixtures" do
    manifest = ConformanceSteps.read("fixtures/flag-files/manifest.json")
    base = manifest.fetch("base")
    base_flags = JSON.parse(ConformanceSteps.fixture(base)).fetch("flags").keys

    rollout = ConformanceSteps.read("vectors/rollout.json")
    rollout_vectors = rollout.fetch("flags").to_h { |entry| [entry.fetch("flag"), entry.fetch("vectors")] }
    many_keys = ConformanceSteps.read("vectors/rollout-10000.json")

    def boolean_details(flag, default_value, targeting_key: :none)
      evaluation_context = OpenFeature::SDK::EvaluationContext.new(targeting_key:) unless targeting_key == :none
      client.fetch_boolean_details(flag_key: flag, default_value:, evaluation_context:)
    end

    # Each evaluation is named as ONBOARDING.md names it, and every mismatch is reported, not only the first.
    def expect_rollout(file, flag, share, vectors, keyless)
      mismatches = vectors.filter_map do |name, targeting_key, variant|
        expected = {value: variant == "on", variant:, reason: "TARGETING_MATCH", error_code: nil}
        actual = boolean_details(flag, variant != "on", targeting_key:).then { |details| expected.keys.to_h { |name| [name, details.public_send(name)] } }
        "#{file} #{flag} #{name}: #{actual}" unless actual == expected
      end
      keyless.each do |context|
        expected = {value: false, variant: "off", reason: "DEFAULT", error_code: nil}
        targeting_key = context.fetch("targetingKey", :none)
        actual = boolean_details(flag, true, targeting_key:).then { |details| expected.keys.to_h { |name| [name, details.public_send(name)] } }
        mismatches << "#{file} #{flag} #{context.fetch("id")}: #{actual}" unless actual == expected
      end
      expect(mismatches).to be_empty, "at #{share}%, expected these to evaluate as listed:\n#{mismatches.join("\n")}"
    end

    def load_fixture(base, file)
      run_step({"step" => "serve", "file" => {"fixture" => base, "etag" => '"base"'}})
      @leak_keys = [ConformanceSteps::FIXTURE_KEY]
      run_step({"step" => "start"}, sdk_key: ConformanceSteps::FIXTURE_KEY)
      expect_startup(true)
      expect(requests_since.size).to eq(1)
      before = yield if block_given?
      run_step({"step" => "serve", "file" => {"fixture" => file, "etag" => '"fixture"'}})
      run_step({"step" => "advance", "ms" => 5000})
      expect(requests_since.size).to eq(1)
      before
    end

    manifest.fetch("fixtures").each do |entry|
      file = entry.fetch("file")
      if entry.fetch("expect") == "accepted"
        it "accepts #{file} and serves its flags" do
          load_fixture(base, file)

          entry.fetch("flags").each do |flag, evaluation|
            if evaluation.key?("rollout")
              share = evaluation.fetch("rollout")
              vectors = rollout_vectors.fetch(flag).map { |vector| vector.values_at("id", "targetingKey").push(vector.dig("expect", share.to_s)) }
              if many_keys.fetch("flag") == flag && many_keys.fetch("shares").include?(share)
                vectors += many_keys.fetch("vectors").map { |vector| vector.values_at("targetingKey", "targetingKey").push(vector.dig("expect", share.to_s)) }
              end
              keyless = rollout.fetch("keyless").select { |context| ConformanceSteps.missing(context["requires"]).empty? }
              expect(rollout.fetch("keyless") - keyless).to be_empty, "skipped keyless contexts the harness cannot pass"
              expect(vectors.map(&:last)).to all(be_a(String)), "a vector has no expectation at #{share}%"
              expect_rollout(file, flag, share, vectors, keyless)
            elsif evaluation.fetch("reason") == "DISABLED"
              [true, false].each do |default_value|
                expect(boolean_details(flag, default_value))
                  .to have_attributes(value: default_value, variant: nil, reason: "DISABLED", error_code: nil)
              end
            else
              expect(boolean_details(flag, !evaluation.fetch("value")))
                .to have_attributes(evaluation.transform_keys(&:to_sym).merge(error_code: nil))
            end
          end
          entry.fetch("absent").each do |flag|
            expect(boolean_details(flag, true)).to have_attributes(value: true, reason: "ERROR", error_code: "FLAG_NOT_FOUND")
          end
        end
      else
        it "rejects #{file} (#{entry.fetch("rule")}): #{entry.fetch("why")}" do
          missing = ConformanceSteps.missing(%w[status logs])
          skip "needs #{missing.join(", ")}" if missing.any?

          served = ->(flag) { boolean_details(flag, false).then { |details| [details.value, details.variant, details.reason, details.error_code] } }
          before = load_fixture(base, file) { base_flags.to_h { |flag| [flag, served.call(flag)] } }

          expect(base_flags.to_h { |flag| [flag, served.call(flag)] }).to eq(before)
          expect(client.provider_status).to eq("READY")
          expect(logger.take_categories).to eq([[:warn, "file-rejected"]])
        end
      end
    end
  end

  describe "scenarios" do
    Dir[File.join(ConformanceSteps::SUITE, "scenarios", "*.json")].sort.each do |path|
      scenario = JSON.parse(File.read(path))
      id = scenario.fetch("id")

      it "#{id}: #{scenario.fetch("title")}" do
        missing = ConformanceSteps.missing(scenario["requires"])
        skip "#{id} needs #{missing.join(", ")}" if missing.any?

        @leak_keys = [scenario["sdkKey"]].compact
        skipped = []
        scenario.fetch("steps").each.with_index(1) do |step, position|
          label = "#{id} ##{position} #{step.fetch("step")}"
          if ConformanceSteps.missing(step["requires"]).any?
            skipped << label
            end_window(step.fetch("step"))
            next
          end

          begin
            run_step(step, sdk_key: scenario["sdkKey"], options: scenario.fetch("options", {}))
          rescue RSpec::Expectations::ExpectationNotMetError, StandardError => e
            raise e.exception("#{label}: #{e.message}")
          end
        end
        skip "skipped #{skipped.join(", ")}" if skipped.any?
      end
    end

    # A skipped counting step still ends its window.
    def end_window(kind)
      case kind
      when "expectRequests" then requests_since
      when "expectEvents" then delivered_events.clear
      when "expectLogs" then logger.take_categories
      end
    end
  end
end
