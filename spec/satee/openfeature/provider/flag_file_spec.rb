# frozen_string_literal: true

require "json"

RSpec.describe Satee::OpenFeature::Provider::FlagFile do
  let(:fixture) { File.read(File.expand_path("../../../fixtures/flags.json", __dir__)) }
  let(:valid) { JSON.parse(fixture) }
  let(:flag) { valid.dig("flags", "beta-banner") }

  def parse(document)
    described_class.parse(JSON.generate(document))
  end

  def with_flag(definition)
    valid.merge("flags" => valid["flags"].merge("beta-banner" => definition))
  end

  def with_metadata(metadata)
    valid.merge("metadata" => metadata)
  end

  def refuse(json, reason)
    expect { described_class.parse(json) }.to raise_error(Satee::OpenFeature::Provider::InvalidFlagFile, reason)
  end

  it "reads the revision and each flag's state and default variant" do
    file = described_class.parse(fixture)

    expect(file.revision).to eq(42)
    expect(file.flags).to eq(
      "beta-banner" => Satee::OpenFeature::Provider::Flag.new(enabled: true, variant: "off"),
      "new-checkout" => Satee::OpenFeature::Provider::Flag.new(enabled: true, variant: "on")
    )
    expect(file.flags.transform_values(&:value)).to eq("beta-banner" => false, "new-checkout" => true)
  end

  it "accepts a file with no flags" do
    expect(parse(valid.merge("flags" => {})).flags).to be_empty
  end

  it "accepts the variants in either order" do
    expect(parse(with_flag(flag.merge("variants" => {"off" => false, "on" => true}))).flags.fetch("beta-banner").value)
      .to be(false)
  end

  it "reads a disabled flag as disabled" do
    expect(parse(with_flag(flag.merge("state" => "DISABLED"))).flags.fetch("beta-banner").enabled).to be(false)
  end

  it "ignores what it does not read" do
    document = with_flag(flag.merge("description" => "x"))
      .merge("metadata" => {"revision" => 0, "owner" => "x"}, "$schema" => 1)

    expect(parse(document).revision).to eq(0)
  end

  it "accepts the largest revision a JSON number holds exactly" do
    expect(parse(with_metadata("revision" => 2**53 - 1)).revision).to eq(2**53 - 1)
  end

  it "builds a file only by parsing it" do
    expect { described_class.new(revision: 1, flags: {}) }.to raise_error(NoMethodError)
  end

  it "keeps the held flags frozen, so a caller cannot change them" do
    file = described_class.parse(fixture)

    expect(file).to be_frozen
    expect(file.flags).to be_frozen
  end

  it "names a refused flag by at most its first 64 characters" do
    refuse(JSON.generate(valid.merge("flags" => {"#{"a" * 64}b" => true})), %(flag "#{"a" * 64}" is not an object))
  end

  it "escapes a refused flag's name to ASCII, so it cannot reorder a log line" do
    refuse(JSON.generate(valid.merge("flags" => {"a\u202Eb" => true})), 'flag "a\\u202Eb" is not an object')
  end

  {
    "broken JSON" => ["{", "the file is not valid JSON or repeats a member name"],
    "a member name repeated in an unread object" => [
      '{"metadata":{"revision":1,"publishedAt":"a","publishedAt":"b"},"flags":{}}',
      "the file is not valid JSON or repeats a member name"
    ],
    "a document that is not an object" => ["[]", "the file is not a JSON object"]
  }.each do |description, (json, reason)|
    it "refuses #{description}" do
      refuse(json, reason)
    end
  end

  revision_reason = "metadata.revision is not an integer from 0 to 2^53 - 1"
  {
    "missing metadata" => [->(doc) { doc.except("metadata") }, "metadata is not an object"],
    "a missing revision" => [->(doc) { doc.merge("metadata" => {}) }, revision_reason],
    "a string revision" => [->(doc) { doc.merge("metadata" => {"revision" => "42"}) }, revision_reason],
    "a negative revision" => [->(doc) { doc.merge("metadata" => {"revision" => -1}) }, revision_reason],
    "a fractional revision" => [->(doc) { doc.merge("metadata" => {"revision" => 4.2}) }, revision_reason],
    "a revision past 2^53 - 1" => [->(doc) { doc.merge("metadata" => {"revision" => 2**53}) }, revision_reason],
    "missing flags" => [->(doc) { doc.except("flags") }, "flags is not an object"]
  }.each do |description, (change, reason)|
    it "refuses #{description}" do
      refuse(JSON.generate(change.call(valid)), reason)
    end
  end

  variants_reason = 'flag "beta-banner" does not have exactly the variants on: true and off: false'
  default_reason = 'flag "beta-banner" has a defaultVariant other than "on" or "off"'
  state_reason = 'flag "beta-banner" has a state other than "ENABLED" or "DISABLED"'
  {
    "a flag that is not an object" => [->(_) { true }, 'flag "beta-banner" is not an object'],
    "an unknown state" => [->(f) { f.merge("state" => "ARCHIVED") }, state_reason],
    "a missing state" => [->(f) { f.except("state") }, state_reason],
    "a missing variant" => [->(f) { f.merge("variants" => {"on" => true}) }, variants_reason],
    "an extra variant" => [->(f) { f.merge("variants" => f["variants"].merge("maybe" => true)) }, variants_reason],
    "a variant that is not a boolean" => [->(f) { f.merge("variants" => {"on" => 1, "off" => 0}) }, variants_reason],
    "swapped variant values" => [->(f) { f.merge("variants" => {"on" => false, "off" => true}) }, variants_reason],
    "a default variant other than on or off" => [->(f) { f.merge("defaultVariant" => "maybe") }, default_reason],
    "a missing default variant" => [->(f) { f.except("defaultVariant") }, default_reason]
  }.each do |description, (change, reason)|
    it "refuses the whole file for #{description}" do
      refuse(JSON.generate(with_flag(change.call(flag))), reason)
    end
  end

  describe "a rolled-out flag" do
    def rollout(buckets, default_variant: "off", state: "ENABLED", **extra)
      flag.merge("state" => state, "defaultVariant" => default_variant, "targeting" => {"fractional" => buckets, **extra})
    end

    it "reads its share" do
      expect(parse(with_flag(rollout([["on", 10], ["off", 90]]))).flags.fetch("beta-banner"))
        .to eq(Satee::OpenFeature::Provider::Flag.new(enabled: true, variant: "off", share: 10))
    end

    it "accepts the rollout at 0 and 100" do
      shares = [[0, 100], [100, 0]].map { |on, off| parse(with_flag(rollout([["on", on], ["off", off]]))).flags.fetch("beta-banner").share }

      expect(shares).to eq([0, 100])
    end

    it "reads a plain flag as having no share" do
      expect(parse(valid).flags.fetch("beta-banner").share).to be_nil
    end

    targeting_reason = 'flag "beta-banner" has targeting other than a rollout to a share of users'
    {
      "another JSON Logic operator" => {"if" => [true, "on", "off"]},
      "empty targeting" => {},
      "null targeting" => nil,
      "an extra key next to fractional" => {"fractional" => [["on", 10], ["off", 90]], "if" => []},
      "a value to bucket on" => {"fractional" => [{"var" => "email"}, ["on", 10], ["off", 90]]},
      "off before on" => {"fractional" => [["off", 90], ["on", 10]]},
      "one bucket" => {"fractional" => [["on", 100]]},
      "three buckets" => {"fractional" => [["on", 10], ["off", 80], ["on", 10]]},
      "other variant names" => {"fractional" => [["yes", 10], ["no", 90]]},
      "a missing weight" => {"fractional" => [["on"], ["off", 90]]},
      "a negative weight" => {"fractional" => [["on", -10], ["off", 110]]},
      "a fractional weight" => {"fractional" => [["on", 10.5], ["off", 89.5]]},
      "a whole weight written with a fraction" => {"fractional" => [["on", 10.0], ["off", 90.0]]},
      "a string weight" => {"fractional" => [["on", "10"], ["off", 90]]},
      "a boolean weight" => {"fractional" => [["on", true], ["off", 90]]},
      "weights that do not sum to 100" => {"fractional" => [["on", 1], ["off", 9]]},
      "fractional that is not an array" => {"fractional" => "10%"}
    }.each do |description, targeting|
      it "refuses the whole file for #{description}" do
        refuse(JSON.generate(with_flag(flag.merge("targeting" => targeting))), targeting_reason)
      end
    end

    it "refuses the whole file for invalid targeting on a disabled flag" do
      refuse(JSON.generate(with_flag(flag.merge("state" => "DISABLED", "targeting" => {}))), targeting_reason)
    end

    it "refuses the whole file for a rollout whose default variant is on" do
      refuse(JSON.generate(with_flag(rollout([["on", 10], ["off", 90]], default_variant: "on"))),
        'flag "beta-banner" has targeting but a defaultVariant other than "off"')
    end

    it "refuses the whole file for a member name repeated inside targeting" do
      json = JSON.generate(with_flag(flag.merge("targeting" => {"fractional" => [["on", 10], ["off", 90]]})))
        .sub('"fractional":', '"fractional":[],"fractional":')

      refuse(json, "the file is not valid JSON or repeats a member name")
    end
  end

  describe "#changed_keys" do
    def file(flags)
      parse("metadata" => {"revision" => 1}, "flags" => flags.transform_values { |(state, variant)|
        {"state" => state, "variants" => {"on" => true, "off" => false}, "defaultVariant" => variant}
      })
    end

    let(:previous) do
      file("same" => %w[ENABLED on], "flipped" => %w[ENABLED on], "disabled" => %w[ENABLED on],
        "quiet" => %w[DISABLED on], "removed" => %w[ENABLED on])
    end

    it "lists keys added, removed, whose state changed, or enabled in both with another variant" do
      current = file("same" => %w[ENABLED on], "flipped" => %w[ENABLED off], "disabled" => %w[DISABLED on],
        "quiet" => %w[DISABLED off], "added" => %w[DISABLED off])

      expect(current.changed_keys(previous)).to contain_exactly("flipped", "disabled", "removed", "added")
    end

    it "lists a flag enabled in both files whose share changed, or that went between plain and rolled out" do
      rollout = ->(share, state = "ENABLED") {
        {"state" => state, "variants" => {"on" => true, "off" => false}, "defaultVariant" => "off",
         "targeting" => {"fractional" => [["on", share], ["off", 100 - share]]}}
      }
      plain = {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => "off"}
      before = parse("metadata" => {"revision" => 1},
        "flags" => {"raised" => rollout.call(10), "kept" => rollout.call(50), "started" => plain, "ended" => rollout.call(10),
                    "paused" => rollout.call(10, "DISABLED")})
      after = parse("metadata" => {"revision" => 2},
        "flags" => {"raised" => rollout.call(50), "kept" => rollout.call(50), "started" => rollout.call(10), "ended" => plain,
                    "paused" => rollout.call(50, "DISABLED")})

      expect(after.changed_keys(before)).to contain_exactly("raised", "started", "ended")
    end

    it "lists nothing for the same flags" do
      expect(previous.changed_keys(previous)).to be_empty
    end
  end
end
