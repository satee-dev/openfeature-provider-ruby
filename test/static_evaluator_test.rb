# frozen_string_literal: true

require_relative "test_helper"

class StaticEvaluatorTest < Minitest::Test
  FILE_METADATA = {"revision" => 42, "publishedAt" => "2026-11-26T10:15:00Z"}.freeze
  DEFAULTS = {boolean: false, string: "d", number: 0, integer: 0, float: 0.0, object: {}}.freeze

  def flag_set(**flags)
    body = JSON.generate("metadata" => FILE_METADATA, "flags" => flags.transform_keys(&:to_s))
    OpenFeature::Satee::FlagFile.parse(body)
  end

  def flag(variants, default_variant, state: "ENABLED", **extra)
    {"state" => state, "variants" => variants, "defaultVariant" => default_variant, **extra}
  end

  def evaluate(flags, type, key: "x") =
    OpenFeature::Satee::StaticEvaluator.new.evaluate(flags, flag_key: key, type:, default_value: DEFAULTS[type]).to_h

  def test_serves_the_default_variant_of_an_enabled_flag
    assert_equal({value: true, reason: "STATIC", variant: "on", error_code: nil, error_message: nil,
                  flag_metadata: FILE_METADATA},
      evaluate(flag_set(x: flag({"on" => true, "off" => false}, "on")), :boolean))
    assert_equal false, evaluate(flag_set(x: flag({"on" => true, "off" => false}, "off")), :boolean)[:value]
  end

  def test_returns_the_default_for_a_missing_flag_with_the_file_metadata
    assert_equal({value: false, reason: "ERROR", variant: nil, error_code: "FLAG_NOT_FOUND",
                  error_message: "flag 'nope' not found", flag_metadata: FILE_METADATA},
      evaluate(flag_set, :boolean, key: "nope"))
  end

  def test_returns_the_default_for_a_disabled_flag_whatever_its_type
    flags = flag_set(x: flag({"on" => true}, "on", state: "DISABLED"))
    DEFAULTS.each do |type, default|
      assert_equal({value: default, reason: "DISABLED", variant: nil, error_code: nil, error_message: nil,
                    flag_metadata: FILE_METADATA}, evaluate(flags, type))
    end
  end

  def test_reports_a_type_mismatch_naming_both_types
    {
      [true, :string] => "Expected string, got boolean",
      [true, :object] => "Expected object, got boolean",
      ["red", :boolean] => "Expected boolean, got string",
      [1, :float] => "Expected float, got integer",
      [1.5, :integer] => "Expected integer, got float",
      [nil, :object] => "Expected object, got null",
      [[1], :string] => "Expected string, got object"
    }.each do |(value, type), expectation|
      result = evaluate(flag_set(x: flag({"a" => value}, "a")), type)
      assert_equal "TYPE_MISMATCH", result[:error_code]
      assert_equal "ERROR", result[:reason]
      assert_equal DEFAULTS[type], result[:value]
      assert_equal "Evaluated type of the flag x does not match. #{expectation}", result[:error_message]
      assert_equal FILE_METADATA, result[:flag_metadata]
    end
  end

  def test_serves_values_of_every_type_their_getter_accepts
    {
      ["red", :string] => "red", [3, :number] => 3, [3.5, :number] => 3.5, [3, :integer] => 3,
      [3.5, :float] => 3.5, [{"a" => [1]}, :object] => {"a" => [1]}, [[1], :object] => [1]
    }.each do |(value, type), expected|
      assert_equal [expected, "STATIC"], evaluate(flag_set(x: flag({"a" => value}, "a")), type).values_at(:value, :reason)
    end
  end

  def test_returns_the_default_for_an_empty_default_variant_as_flagd_does
    assert_equal({value: false, reason: "DEFAULT", variant: nil, error_code: nil, error_message: nil,
                  flag_metadata: FILE_METADATA}, evaluate(flag_set(x: flag({"" => true}, "")), :boolean))
  end

  def test_carries_flag_metadata_merged_over_the_file_metadata
    flags = flag_set(x: flag({"on" => true}, "on", "metadata" => {"revision" => 7, "owner" => "a"}))
    assert_equal FILE_METADATA.merge("revision" => 7, "owner" => "a"), evaluate(flags, :boolean)[:flag_metadata]
  end

  def test_hands_out_frozen_values
    value = evaluate(flag_set(x: flag({"a" => {"list" => [1]}}, "a")), :object)[:value]
    assert value.frozen?
    assert value["list"].frozen?
  end
end
