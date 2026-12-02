# frozen_string_literal: true

require "json"

RSpec.describe Satee::OpenFeature::Provider::Bucket do
  vectors = JSON.parse(File.read(File.expand_path("../../../conformance/vectors/rollout.json", __dir__)))
    .fetch("flags").flat_map { |entry| entry.fetch("vectors").map { |vector| [entry.fetch("flag"), vector] } }
    .select { |_, vector| vector.key?("input") }

  vectors.each do |flag, vector|
    context "for #{flag} and #{vector.fetch("id")}" do
      let(:input) { described_class.input(flag, vector.fetch("targetingKey")) }

      it "encodes the pair as a CBOR array of two text strings" do
        expect(input.unpack1("H*")).to eq(vector.fetch("input"))
      end

      it "hashes the input with MurmurHash3 x86 32-bit, seed 0" do
        expect(Satee::OpenFeature::Provider::Murmur3.hash32(input)).to eq(vector.fetch("hash"))
      end

      it "places the key in its bucket" do
        expect(described_class.of(flag, vector.fetch("targetingKey"))).to eq(vector.fetch("bucket"))
      end
    end
  end

  it "writes a two-byte length header from 256 bytes up to 65,535" do
    expect(described_class.input("f", "x" * 0xffff).byteslice(3, 3).unpack1("H*")).to eq("79ffff")
  end

  it "writes a four-byte length header from 65,536 bytes" do
    expect(described_class.input("f", "x" * 0x1_0000).byteslice(3, 5).unpack1("H*")).to eq("7a00010000")
  end
end
