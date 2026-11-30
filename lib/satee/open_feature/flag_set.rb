# frozen_string_literal: true

module Satee
  module OpenFeature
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
  end
end
