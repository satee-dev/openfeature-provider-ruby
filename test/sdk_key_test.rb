# frozen_string_literal: true

require_relative "test_helper"

class SdkKeyTest < Minitest::Test
  SdkKey = OpenFeature::Satee::SdkKey
  ConfigurationError = OpenFeature::Satee::ConfigurationError

  [
    nil,
    "",
    "abcd1234",
    "satee_sdk_abcd1234",
    "satee_server_",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6x",
    "satee_server_0Rq2mXv9KpL4nTz8WbY3cHd6",
    "satee_server_ORq2mXv9KpL4nTz8WbY3cHd6",
    "satee_server_IRq2mXv9KpL4nTz8WbY3cHd6",
    "satee_server_lRq2mXv9KpL4nTz8WbY3cHd6",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6\n",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6\r\n",
    "\nsatee_server_7Rq2mXv9KpL4nTz8WbY3cHd6",
    "satee_server_7Rq2mXv9KpL4nTz8W\nbY3cHd6",
    "satee_server_../other?x#9876abcdefghijk",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cH\xFF\xFF".b,
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd\xFF",
    "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6".encode("UTF-16LE"),
    :satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6,
    ["satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6"],
    Struct.new(:to_s, :to_str).new("satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6", "satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6")
  ].each_with_index do |value, index|
    define_method(:"test_rejects_#{index}_#{value.inspect}") do
      error = assert_raises(ConfigurationError) { SdkKey.parse(value) }
      assert_equal(
        'Satee SDK key is missing or is not a server key ("satee_server_" followed by 24 characters). ' \
        "Set SATEE_SDK_KEY to the key from the Setup page.",
        error.message
      )
    end
  end

  def test_rejects_a_browser_key_with_a_message_saying_so
    error = assert_raises(ConfigurationError) { SdkKey.parse("satee_client_7Rq2mXv9KpL4nTz8WbY3cHd6") }
    assert_equal "This is a browser key. Use the server key from the Setup page.", error.message
  end

  def test_configuration_errors_are_argument_errors
    assert_raises(ArgumentError) { SdkKey.parse(nil) }
  end

  def test_derives_the_file_path_from_the_key_as_the_published_test_vector_says
    assert_equal "/v1/b0c0c965477220edb232a9cabcfb54fc/flags.json",
      SdkKey.parse("satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6").flag_file_path
  end

  def test_names_the_key_by_its_last_four_characters_only
    key = SdkKey.parse("satee_server_7Rq2mXv9KpL4nTz8WbY3cHd6")
    assert_equal "key ending cHd6", key.hint
    refute_includes key.inspect, "7Rq2mXv9KpL4nTz8WbY3"
    refute_includes key.instance_variables.map { key.instance_variable_get(it).to_s }.join, "7Rq2mXv9KpL4nTz8WbY3"
  end
end
