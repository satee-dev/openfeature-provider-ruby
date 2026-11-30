# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # A poll that installed a new flag set, with the keys whose flags changed.
      Loaded = Data.define(:changed)
      private_constant :Loaded
    end
  end
end
