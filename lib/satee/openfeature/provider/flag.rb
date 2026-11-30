# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      class Flag < Data.define(:enabled, :variant)
        def value = variant == "on"
      end
    end
  end
end
