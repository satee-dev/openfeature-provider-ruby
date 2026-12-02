# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # MurmurHash3, the x86 32-bit variant.
      module Murmur3
        MASK = 0xffff_ffff
        C1 = 0xcc9e_2d51
        C2 = 0x1b87_3593
        private_constant :MASK, :C1, :C2

        # The hash of a string's bytes, whatever its encoding, as an unsigned 32-bit integer.
        def self.hash32(bytes, seed = 0)
          length = bytes.bytesize
          whole = length / 4
          hash = seed & MASK

          blocks = bytes.unpack("V#{whole}") #: Array[Integer]
          blocks.each do |block|
            hash ^= scramble(block)
            hash = rotate(hash, 13)
            hash = (hash * 5 + 0xe654_6b64) & MASK
          end

          tail = 0
          bytes.byteslice(whole * 4, length - whole * 4).to_s.each_byte.with_index do |byte, index|
            tail |= byte << (8 * index)
          end
          hash ^= scramble(tail) unless length % 4 == 0

          finalize(hash ^ (length & MASK))
        end

        def self.scramble(block)
          (rotate((block * C1) & MASK, 15) * C2) & MASK
        end

        def self.rotate(value, bits)
          ((value << bits) | (value >> (32 - bits))) & MASK
        end

        def self.finalize(hash)
          hash ^= hash >> 16
          hash = (hash * 0x85eb_ca6b) & MASK
          hash ^= hash >> 13
          hash = (hash * 0xc2b2_ae35) & MASK
          hash ^ (hash >> 16)
        end
        private_class_method :scramble, :rotate, :finalize
      end
    end
  end
end
