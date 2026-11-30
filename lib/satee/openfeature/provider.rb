# frozen_string_literal: true

require "zeitwerk"

module Satee
  module OpenFeature
    class Provider
      # The loader owns only this class's directory, so it never claims the Satee or
      # Satee::OpenFeature namespaces another gem may also define.
      loader = Zeitwerk::Loader.new
      loader.tag = "satee-openfeature-provider"
      loader.inflector = Zeitwerk::GemInflector.new(__FILE__)
      loader.push_dir("#{__dir__}/provider", namespace: self)
      loader.setup

      def initialize(sdk_key: ENV["SATEE_SDK_KEY"])
        @sdk_key = SdkKey.new(sdk_key)
      end
    end
  end
end
