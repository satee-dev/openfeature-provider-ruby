# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      class ConfigurationError < Error
        # Lets a caller tell the mistakes apart without matching messages.
        attr_reader :category

        def initialize(message, category:)
          super(message)
          @category = category
        end
      end
    end
  end
end
