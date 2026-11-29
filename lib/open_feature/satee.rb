# frozen_string_literal: true

require "open_feature/sdk"

module OpenFeature
  module Satee
    class Error < StandardError; end
  end
end

require_relative "satee/version"
require_relative "satee/sdk_key"
require_relative "satee/flag_file"
require_relative "satee/static_evaluator"
require_relative "satee/fetcher"
require_relative "satee/provider"
require_relative "satee/fork_hook"
