# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # An error that no server or network causes, kept as its class and a message with the given texts hidden.
      # Building one never raises, so it can be built in any rescue.
      Defect = Data.define(:error_class, :message) do
        def self.from(error, hiding: {})
          message = hiding.reduce(error.message.to_s) { |text, (secret, label)| text.gsub(secret, label) }
          new(error_class: error.class, message:)
        rescue
          new(error_class: error.class, message: "(its message could not be shown)")
        end
      end
    end
  end
end
