# frozen_string_literal: true

module Satee
  module OpenFeature
    # Raised when the provider is built with an SDK key that cannot work, so a misconfigured app fails at boot.
    class ConfigurationError < ArgumentError; end
  end
end
