# frozen_string_literal: true

require "open_feature/sdk"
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

      NAME = "Satee"

      ResolutionDetails = ::OpenFeature::SDK::Provider::ResolutionDetails
      ErrorCode = ::OpenFeature::SDK::Provider::ErrorCode
      Reason = ::OpenFeature::SDK::Provider::Reason
      private_constant :NAME, :ResolutionDetails, :ErrorCode, :Reason

      attr_reader :metadata

      def initialize(sdk_key: ENV["SATEE_SDK_KEY"])
        @sdk_key = SdkKey.new(sdk_key)
        @metadata = ::OpenFeature::SDK::Provider::ProviderMetadata.new(name: NAME).freeze
        @flag_file = nil
      end

      def fetch_boolean_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :boolean)
      end

      def fetch_string_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :string)
      end

      def fetch_number_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :number)
      end

      def fetch_integer_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :integer)
      end

      def fetch_float_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :float)
      end

      def fetch_object_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :object)
      end

      private

      # The one way held flags change. An evaluation reads whichever file was held when it started.
      def replace_flags(flag_file)
        @flag_file = flag_file
      end

      def resolve(flag_key, default_value, type)
        flag_file = @flag_file
        return error(default_value, ErrorCode::PROVIDER_NOT_READY, "Flags have not loaded yet") unless flag_file

        flag = flag_file.flags[flag_key]
        return error(default_value, ErrorCode::FLAG_NOT_FOUND, "Flag #{flag_key.inspect} was not found") unless flag

        return ResolutionDetails.new(value: default_value, reason: Reason::DISABLED) unless flag.enabled
        unless type == :boolean
          return error(default_value, ErrorCode::TYPE_MISMATCH, "Flag #{flag_key.inspect} is a boolean, not #{type}")
        end

        ResolutionDetails.new(value: flag.value, variant: flag.variant, reason: Reason::STATIC)
      end

      def error(default_value, code, message)
        ResolutionDetails.new(value: default_value, reason: Reason::ERROR, error_code: code, error_message: message)
      end
    end
  end
end
