# frozen_string_literal: true

require_relative "test_helper"

class FlagFileTest < Minitest::Test
  FlagFile = OpenFeature::Satee::FlagFile
  FlagFileError = OpenFeature::Satee::FlagFileError
  EXAMPLE = File.read(File.join(__dir__, "fixtures/flags.example.json"))

  def file(revision: 42, metadata: {"revision" => revision}, **flags)
    JSON.generate("metadata" => metadata, "flags" => flags.transform_keys(&:to_s))
  end

  def on(**extra) = {"state" => "ENABLED", "variants" => {"on" => true, "off" => false}, "defaultVariant" => "on", **extra}

  def assert_rejected(body, reason, held_revision: nil)
    error = assert_raises(FlagFileError) { FlagFile.parse(body, held_revision:) }
    assert_equal reason, error.message
  end

  def test_reads_the_shared_fixture
    flag_set = FlagFile.parse(EXAMPLE)
    assert_equal 42, flag_set.revision
    assert_equal %w[beta-banner new-checkout], flag_set.flags.keys
    assert Ractor.shareable?(flag_set)
  end

  {
    "half a file" => [EXAMPLE[0, EXAMPLE.size / 2], "file is not valid JSON"],
    "a byte order mark" => ["\uFEFF#{EXAMPLE}", "file is not valid JSON"],
    "nesting past the parser's limit" => ["[" * 200 + "]" * 200, "file is not valid JSON"],
    "an array" => ["[]", "file is not a Satee flag file"],
    "null flags" => ['{"metadata":{"revision":1},"flags":null}', "file is not a Satee flag file"],
    "shared evaluators" => ['{"metadata":{"revision":1},"flags":{},"$evaluators":{}}', "file is not a Satee flag file"]
  }.each do |name, (body, reason)|
    define_method(:"test_rejects_#{name.tr(" '", "__")}") { assert_rejected(body, reason) }
  end

  def test_rejects_targeting_rules_including_null_ones
    assert_rejected file(x: on("targeting" => {"if" => [true, "on", "off"]})), "file carries targeting rules"
    assert_rejected file(x: on("targeting" => nil)), "file carries targeting rules"
  end

  def test_accepts_empty_targeting
    assert_equal ["x"], FlagFile.parse(file(x: on("targeting" => {}))).flags.keys
  end

  def test_rejects_a_flag_whose_default_is_not_among_its_variants
    reason = 'flag "x" needs variants and a defaultVariant among them'
    assert_rejected file(x: on("defaultVariant" => "maybe")), reason
    assert_rejected file(x: on("variants" => {})), reason
    assert_rejected file(x: on("defaultVariant" => nil)), reason
    assert_rejected file(x: on("variants" => [true])), reason
    assert_rejected file(x: true), reason
  end

  def test_rejects_a_file_without_an_integer_revision
    reason = "file has no integer metadata.revision"
    assert_rejected file(metadata: {}, x: on), reason
    assert_rejected file(revision: "42", x: on), reason
    assert_rejected file(revision: 42.5, x: on), reason
    assert_rejected '{"flags":{}}', reason
  end

  def test_reads_whole_number_revisions_written_as_floats
    assert_equal 43, FlagFile.parse('{"metadata":{"revision":43.0},"flags":{}}').revision
    assert_equal 100, FlagFile.parse('{"metadata":{"revision":1e2},"flags":{}}').revision
    assert_equal(-1, FlagFile.parse('{"metadata":{"revision":-1},"flags":{}}').revision)
  end

  def test_rejects_an_older_revision_and_takes_the_same_one
    assert_rejected file(revision: 41), "revision 41 is older than the held revision 42", held_revision: 42
    assert_equal 42, FlagFile.parse(file(revision: 42), held_revision: 42).revision
  end

  def test_rejects_a_flag_without_a_valid_state
    assert_rejected file(x: on.except("state")), "file is not a valid flagd configuration"
    assert_rejected file(x: on("state" => "ON")), "file is not a valid flagd configuration"
  end

  def test_keeps_only_the_fields_it_evaluates
    flags = FlagFile.parse(file(x: on("description" => "d", "$evaluators" => {}))).flags
    assert_equal %w[state variants defaultVariant], flags["x"].keys
  end

  def test_takes_the_last_of_duplicate_keys
    body = '{"metadata":{"revision":1},"flags":{"x":{"state":"ENABLED","variants":{"on":true},' \
      '"defaultVariant":"on","variants":{"on":false}}}}'
    assert_equal({"on" => false}, FlagFile.parse(body).flags["x"]["variants"])
  end

  def test_quotes_and_truncates_a_flag_key_it_names
    key = "a\n#{"b" * 200}"
    error = assert_raises(FlagFileError) { FlagFile.parse(file(**{key.to_sym => true})) }
    assert_equal "flag #{key[0, 100].inspect} needs variants and a defaultVariant among them", error.message
    refute_includes error.message, "\n"
  end

  def test_reads_invalid_utf8_as_replacement_characters
    body = file(x: on("variants" => {"on" => "cafX"})).b.sub("cafX", "caf\xC3".b)
    assert_equal "caf\uFFFD", FlagFile.parse(body).flags["x"]["variants"]["on"]
  end

  def test_merges_flag_metadata_over_file_metadata
    flag_set = FlagFile.parse(file(metadata: {"revision" => 42, "publishedAt" => "t"},
      x: on("metadata" => {"revision" => 7, "owner" => "a"}), y: on))
    assert_equal({"revision" => 7, "publishedAt" => "t", "owner" => "a"}, flag_set.metadata_of("x"))
    assert_equal({"revision" => 42, "publishedAt" => "t"}, flag_set.metadata_of("y"))
  end

  def test_names_the_flags_that_changed_between_two_files
    before = FlagFile.parse(file(a: on, b: on, c: on, d: on))
    after = FlagFile.parse(file(revision: 43,
      a: on, b: on("defaultVariant" => "off"), c: on("metadata" => {"owner" => "x"}), e: on))
    assert_equal %w[b c d e], before.changed_keys(after)
  end

  def test_ignores_key_order_and_unread_fields_when_comparing
    before = FlagFile.parse(file(a: on))
    reordered = on.to_a.reverse.to_h.merge("variants" => {"off" => false, "on" => true}, "description" => "new")
    assert_empty before.changed_keys(FlagFile.parse(file(revision: 43, a: reordered)))
  end
end
