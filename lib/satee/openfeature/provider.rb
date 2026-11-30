# frozen_string_literal: true

require "zeitwerk"

module Satee
  module OpenFeature
    class Provider
    end
  end
end

# The loader owns only the provider's own directory, so it never claims the shared Satee or
# Satee::OpenFeature namespaces another gem may also define.
loader = Zeitwerk::Loader.new
loader.tag = "satee-openfeature-provider"
loader.inflector = Zeitwerk::GemInflector.new(__FILE__)
loader.push_dir("#{__dir__}/provider", namespace: Satee::OpenFeature::Provider)
loader.setup
