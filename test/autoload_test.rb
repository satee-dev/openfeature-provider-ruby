# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

class AutoloadTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  # A separate process, so the tests in this one still load constants on first use.
  def test_eager_loads_every_file_without_a_name_mismatch
    script = <<~RUBY
      require "satee/open_feature"
      Satee::OpenFeature.const_get(:LOADER).eager_load(force: true)
      puts Dir[File.join(ARGV[0], "satee/**/*.rb")] - $LOADED_FEATURES
    RUBY
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", LIB, "-e", script, LIB)

    assert status.success?, err
    assert_empty out
  end
end
