# frozen_string_literal: true

require "digest"

module Satee
  module OpenFeature
    class Provider
      # A server SDK key. It holds the key only in a closure, never in an instance variable, so inspect, YAML,
      # Marshal and JSON serializers that walk instance variables cannot reach it.
      class SdkKey
        SERVER_PREFIX = "satee_server_"
        CLIENT_PREFIX = "satee_client_"
        BODY = /\A[1-9A-HJ-NP-Za-km-z]{24}\z/
        PATH_LABEL = "satee-flags-v1:"

        def initialize(value)
          body = validated_body(value)
          define_singleton_method(:path_id) do
            Digest::SHA256.hexdigest(PATH_LABEL + body)[0, 32] #: String
          end
          hint = body[-4..] #: String
          define_singleton_method(:hint) { hint }
          freeze
        end

        def inspect
          "#<#{self.class.name} [REDACTED]>"
        end

        alias_method :to_s, :inspect

        private

        def validated_body(value)
          missing = "Satee SDK key is missing. Set SATEE_SDK_KEY or pass the sdk_key: option."
          malformed = "Satee SDK key must be satee_server_ followed by 24 base58 characters. Check SATEE_SDK_KEY."
          raise ConfigurationError.new(missing, category: :missing) if value.nil? || value == ""
          unless value.is_a?(String) && value.valid_encoding? && value.encoding.ascii_compatible?
            raise ConfigurationError.new(malformed, category: :invalid)
          end
          if value.start_with?(CLIENT_PREFIX)
            raise ConfigurationError.new(
              "Satee SDK key is a browser key (satee_client_). Set SATEE_SDK_KEY to the server key (satee_server_).",
              category: :client_key
            )
          end
          unless value.start_with?(SERVER_PREFIX)
            raise ConfigurationError.new("Satee SDK key must start with satee_server_. Check SATEE_SDK_KEY.",
              category: :invalid)
          end

          body = value.delete_prefix(SERVER_PREFIX)
          raise ConfigurationError.new(malformed, category: :invalid) unless BODY.match?(body)
          body
        end
      end
    end
  end
end
