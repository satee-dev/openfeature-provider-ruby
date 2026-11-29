# frozen_string_literal: true

require "open_feature/sdk"

module Satee
  module OpenFeature
    class Error < StandardError; end
  end
end

require_relative "open_feature/version"
require_relative "open_feature/sdk_key"
require_relative "open_feature/flag_file"
require_relative "open_feature/static_evaluator"
require_relative "open_feature/fetcher"
require_relative "open_feature/provider"
require_relative "open_feature/fork_hook"
