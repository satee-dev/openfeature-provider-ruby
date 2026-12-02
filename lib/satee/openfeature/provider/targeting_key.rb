# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      module TargetingKey
        # The key as UTF-8, or nil when it can't bucket: not a String, empty, or not valid text. A key in another
        # encoding is transcoded, so the same text lands in the same bucket whatever encoding the host holds it in. A
        # binary string declares no encoding, so its bytes are read as UTF-8.
        def self.utf8(value)
          return unless value.is_a?(String) && !value.empty?

          key = (value.encoding == Encoding::BINARY) ? String.new(value, encoding: Encoding::UTF_8) : value.encode(Encoding::UTF_8)
          key if key.valid_encoding?
        rescue EncodingError
          nil
        end
      end
    end
  end
end
