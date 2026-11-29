# frozen_string_literal: true

require "json"

module OpenFeature
  module Satee
    class FlagFileError < StandardError; end

    # A loaded flag file, deeply frozen so threads can share it without locks.
    FlagSet = Data.define(:revision, :metadata, :flags) do
      # Merged on each call: a file's metadata merged into every flag up front grows with flags times keys.
      def metadata_of(key)
        own = flags.dig(key, "metadata")
        return metadata unless own.is_a?(Hash) && !own.empty?

        Ractor.make_shareable(metadata.merge(own))
      end

      def changed_keys(other)
        (flags.keys | other.flags.keys).reject { |key| flags[key] == other.flags[key] }
      end
    end

    module FlagFile
      FLAG_FIELDS = %w[state variants defaultVariant metadata].freeze
      STATES = %w[ENABLED DISABLED].freeze

      def self.parse(body, held_revision: nil)
        file = parse_json(body)
        unless file.is_a?(Hash) && file["flags"].is_a?(Hash) && !file.key?("$evaluators")
          raise FlagFileError, "file is not a Satee flag file"
        end
        raise FlagFileError, "file carries targeting rules" if file["flags"].each_value.any? { targeting?(it) }

        flags = file["flags"].transform_values { it.is_a?(Hash) ? it.slice(*FLAG_FIELDS) : it }
        invalid = flags.find { |_key, flag| !flag?(flag) }&.first
        raise FlagFileError, "flag #{invalid[0, 100].inspect} needs variants and a defaultVariant among them" if invalid

        revision = integer_revision(file["metadata"])
        raise FlagFileError, "file has no integer metadata.revision" unless revision
        if held_revision && revision < held_revision
          raise FlagFileError, "revision #{revision} is older than the held revision #{held_revision}"
        end
        raise FlagFileError, "file is not a valid flagd configuration" unless flags.each_value.all? { STATES.include?(it["state"]) }

        Ractor.make_shareable(FlagSet.new(revision:, metadata: file["metadata"], flags:))
      end

      # Invalid UTF-8 becomes U+FFFD and a byte order mark stays in place, so a file reads as it does in other Satee SDKs.
      def self.parse_json(body)
        JSON.parse(body.b.force_encoding(Encoding::UTF_8).scrub, allow_duplicate_key: true)
      rescue JSON::ParserError
        raise FlagFileError, "file is not valid JSON"
      end

      def self.targeting?(flag) = flag.is_a?(Hash) && flag.key?("targeting") && flag["targeting"] != {}

      def self.flag?(flag)
        flag.is_a?(Hash) && flag["variants"].is_a?(Hash) && flag["defaultVariant"].is_a?(String) &&
          flag["variants"].key?(flag["defaultVariant"])
      end

      def self.integer_revision(metadata)
        revision = metadata["revision"] if metadata.is_a?(Hash)
        case revision
        when Integer then revision
        when Float then revision.to_i if revision.finite? && revision == revision.floor
        end
      end

      private_class_method :parse_json, :targeting?, :flag?, :integer_revision
    end
  end
end
