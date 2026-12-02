# frozen_string_literal: true

require "json"

module Satee
  module OpenFeature
    class Provider
      # A flag file in flagd format, parsed whole: either every flag in it is usable or the file is refused.
      class FlagFile
        MAX_REVISION = 9_007_199_254_740_991
        VARIANTS = {"on" => true, "off" => false}.freeze
        STATES = {"ENABLED" => true, "DISABLED" => false}.freeze
        private_constant :MAX_REVISION, :VARIANTS, :STATES

        attr_reader :revision, :flags

        def self.parse(json)
          document = JSON.parse(json, allow_duplicate_key: false)
          raise InvalidFlagFile, "the file is not a JSON object" unless document.is_a?(Hash)

          metadata = document["metadata"]
          raise InvalidFlagFile, "metadata is not an object" unless metadata.is_a?(Hash)

          revision = metadata["revision"]
          unless revision.is_a?(Integer) && revision.between?(0, MAX_REVISION)
            raise InvalidFlagFile, "metadata.revision is not an integer from 0 to 2^53 - 1"
          end

          flags = document["flags"]
          raise InvalidFlagFile, "flags is not an object" unless flags.is_a?(Hash)

          new(revision:, flags: flags.to_h { |key, definition| [key, parse_flag(key, definition)] })
        rescue JSON::ParserError
          raise InvalidFlagFile, "the file is not valid JSON or repeats a member name"
        end

        def self.parse_flag(key, definition)
          flag = "flag #{key.slice(0, 64).to_s.dump}"
          raise InvalidFlagFile, "#{flag} is not an object" unless definition.is_a?(Hash)

          enabled = STATES.fetch(definition["state"]) do
            raise InvalidFlagFile, "#{flag} has a state other than \"ENABLED\" or \"DISABLED\""
          end
          unless definition["variants"] == VARIANTS
            raise InvalidFlagFile, "#{flag} does not have exactly the variants on: true and off: false"
          end

          variant = definition["defaultVariant"]
          unless VARIANTS.key?(variant)
            raise InvalidFlagFile, "#{flag} has a defaultVariant other than \"on\" or \"off\""
          end

          share = parse_share(flag, definition) if definition.key?("targeting")
          Flag.new(enabled:, variant:, share:)
        end

        # The one targeting a flag may have, written in exactly one way, so every provider evaluates a flag the same way
        # or refuses its file.
        def self.parse_share(flag, definition)
          targeting = definition["targeting"]
          buckets = targeting["fractional"] if targeting.is_a?(Hash) && targeting.keys == ["fractional"]
          share =
            case buckets
            in [["on", Integer => on], ["off", Integer => off]] if on >= 0 && off >= 0 && on + off == 100 then on
            else raise InvalidFlagFile, "#{flag} has targeting other than a rollout to a share of users"
            end
          unless definition["defaultVariant"] == "off"
            raise InvalidFlagFile, "#{flag} has targeting but a defaultVariant other than \"off\""
          end
          share
        end
        private_class_method :parse_flag, :parse_share, :new

        def initialize(revision:, flags:)
          @revision = revision
          @flags = flags.freeze
          freeze
        end

        # Keys added or removed, whose state changed, or that are enabled in both files with another variant or share.
        # A disabled flag serves the caller's default, so its variant or share changing changes nothing.
        def changed_keys(previous)
          (flags.keys | previous.flags.keys).select do |key|
            now = flags[key]
            before = previous.flags[key]
            now.nil? || before.nil? || now.enabled != before.enabled || (now.enabled && (now.variant != before.variant || now.share != before.share))
          end
        end
      end
    end
  end
end
