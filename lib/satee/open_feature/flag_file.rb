# frozen_string_literal: true

require "json"

module Satee
  module OpenFeature
    class FlagFileError < Error; end

    # A loaded flag file, deeply frozen so threads can share it without locks.
    FlagSet = Data.define(:revision, :metadata, :flags)

    class FlagSet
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

    # @api private
    module FlagFile
      FLAG_FIELDS = %w[state variants defaultVariant metadata].freeze
      STATES = %w[ENABLED DISABLED].freeze

      class << self
        def parse(body, held_revision: nil)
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

        private

        def parse_json(body)
          JSON.parse(body, allow_duplicate_key: true)
        rescue JSON::ParserError
          raise FlagFileError, "file is not valid JSON"
        end

        def targeting?(flag) = flag.is_a?(Hash) && flag.key?("targeting") && flag["targeting"] != {} # steep:ignore UnannotatedEmptyCollection

        def flag?(flag)
          flag.is_a?(Hash) && flag["variants"].is_a?(Hash) && flag["defaultVariant"].is_a?(String) &&
            flag["variants"].key?(flag["defaultVariant"])
        end

        def integer_revision(metadata)
          revision = metadata["revision"] if metadata.is_a?(Hash)
          revision if revision.is_a?(Integer)
        end
      end
    end
  end
end
