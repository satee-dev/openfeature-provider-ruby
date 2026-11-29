# frozen_string_literal: true

require "open_feature/sdk"

module OpenFeature
  module Satee
    # @api private
    # Resolves a flag from the flag set alone, ignoring the evaluation context. Flag files carry no targeting yet;
    # an evaluator that reads the context can take its place behind the same #evaluate.
    class StaticEvaluator
      ResolutionDetails = ::OpenFeature::SDK::Provider::ResolutionDetails
      Reason = ::OpenFeature::SDK::Provider::Reason
      ErrorCode = ::OpenFeature::SDK::Provider::ErrorCode

      TYPES = ::OpenFeature::SDK::Client::TYPE_CLASS_MAP

      def evaluate(flag_set, flag_key:, type:, default_value:, evaluation_context: nil)
        flag = flag_set.flags[flag_key]
        unless flag
          return error(default_value, ErrorCode::FLAG_NOT_FOUND, "flag '#{flag_key}' not found", flag_set.metadata)
        end

        metadata = flag_set.metadata_of(flag_key)
        if flag["state"] == "DISABLED"
          return ResolutionDetails.new(value: default_value, reason: Reason::DISABLED, flag_metadata: metadata)
        end

        variant = flag["defaultVariant"]
        return ResolutionDetails.new(value: default_value, reason: Reason::DEFAULT, flag_metadata: metadata) if variant.empty?

        value = flag["variants"][variant]
        unless TYPES.fetch(type).any? { value.is_a?(it) }
          message = "Evaluated type of the flag #{flag_key} does not match. Expected #{type}, got #{type_of(value)}"
          return error(default_value, ErrorCode::TYPE_MISMATCH, message, metadata)
        end
        ResolutionDetails.new(value:, reason: Reason::STATIC, variant:, flag_metadata: metadata)
      end

      private

      def error(default_value, error_code, error_message, flag_metadata)
        ResolutionDetails.new(value: default_value, reason: Reason::ERROR, error_code:, error_message:, flag_metadata:)
      end

      def type_of(value)
        case value
        when true, false then "boolean"
        when nil then "null"
        else TYPES.find { |_type, classes| classes.include?(value.class) }&.first || value.class.name
        end
      end
    end
  end
end
