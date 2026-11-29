# frozen_string_literal: true

require "digest"

module OpenFeature
  module Satee
    class ConfigurationError < ArgumentError; end

    class SdkKey
      PREFIX = "satee_server_"
      BROWSER_PREFIX = "satee_client_"
      SECRET_FORMAT = /\A[1-9A-HJ-NP-Za-km-z]{24}\z/

      def self.parse(value)
        comparable = value.is_a?(String) && value.valid_encoding? && value.encoding.ascii_compatible?
        if comparable && value.start_with?(BROWSER_PREFIX)
          raise ConfigurationError, "This is a browser key. Use the server key from the Setup page."
        end
        secret = value.delete_prefix(PREFIX) if comparable && value.start_with?(PREFIX)
        unless secret&.match?(SECRET_FORMAT)
          raise ConfigurationError,
            "Satee SDK key is missing or is not a server key (\"#{PREFIX}\" followed by 24 characters). " \
            "Set SATEE_SDK_KEY to the key from the Setup page."
        end
        new(secret)
      end

      attr_reader :flag_file_path, :hint

      def initialize(secret)
        # The URL carries a hash rather than the key, so the key stays out of access logs and bucket listings.
        path_id = Digest::SHA256.hexdigest("satee-flags-v1:#{secret}")[0, 32]
        @flag_file_path = "/v1/#{path_id}/flags.json"
        @hint = "key ending #{secret[-4..]}"
        freeze
      end
      private_class_method :new

      def inspect = "#<#{self.class.name} #{hint}>"
    end
  end
end
