# frozen_string_literal: true

require "open_feature/sdk"
require "zeitwerk"

module Satee
  # Serves Satee feature flags to the OpenFeature SDK through Provider.
  module OpenFeature
    LOADER = Zeitwerk::Loader.for_gem_extension(Satee)
    LOADER.setup
    private_constant :LOADER
  end
end

Process.singleton_class.prepend(Satee::OpenFeature::ForkHook)
