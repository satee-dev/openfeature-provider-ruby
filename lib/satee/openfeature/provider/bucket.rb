# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Which of 100 buckets a targeting key falls in for a flag: the same in every Satee provider, so a user gets the
      # same answer from each of them.
      module Bucket
        # Both strings must be valid UTF-8; their bytes are hashed exactly as given.
        def self.of(flag_key, targeting_key)
          (Murmur3.hash32(input(flag_key, targeting_key)) * 100) >> 32
        end

        # The CBOR encoding of the array [flag_key, targeting_key].
        def self.input(flag_key, targeting_key)
          "\x82".b << text(flag_key) << text(targeting_key)
        end

        def self.text(string)
          length = string.bytesize
          header =
            if length < 24 then [0x60 + length].pack("C")
            elsif length < 0x100 then [0x78, length].pack("CC")
            elsif length < 0x1_0000 then [0x79, length].pack("Cn")
            elsif length < 0x1_0000_0000 then [0x7a, length].pack("CN")
            else [0x7b, length].pack("CQ>")
            end
          header << string.b
        end
        private_class_method :text
      end
    end
  end
end
