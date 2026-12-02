# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # share is the percentage of targeting keys a rolled-out flag is on for, and nil for a plain flag.
      class Flag < Data.define(:enabled, :variant, :share)
        def initialize(enabled:, variant:, share: nil)
          super
        end

        def value = variant == "on"
      end
    end
  end
end
