# frozen_string_literal: true

RSpec.describe Satee::OpenFeature::Provider::TargetingKey do
  it "keeps a UTF-8 key as it is" do
    expect(described_class.utf8("ключ")).to eq("ключ")
  end

  it "transcodes a key in another encoding, so the same text gives the same key" do
    [Encoding::Windows_1251, Encoding::KOI8_R, Encoding::UTF_16LE].each do |encoding|
      expect(described_class.utf8("ключ".encode(encoding))).to eq("ключ")
    end
  end

  it "reads a binary key's bytes as UTF-8" do
    expect(described_class.utf8("ключ".b)).to eq("ключ")
  end

  it "does not normalize Unicode" do
    expect(described_class.utf8("é")).to eq("é")
  end

  {
    "missing" => nil,
    "empty" => "",
    "empty in another encoding" => "".encode(Encoding::UTF_16LE),
    "a number" => 5,
    "a boolean" => true,
    "a symbol" => :user,
    "invalid UTF-8" => "user-\xff",
    "binary that is not UTF-8" => "user-\xff".b,
    "invalid in its own encoding" => "user-\xff".dup.force_encoding(Encoding::US_ASCII),
    "a lone surrogate" => "\xED\xA0\x80".dup.force_encoding(Encoding::UTF_8)
  }.each do |description, value|
    it "gives no key for a key that is #{description}" do
      expect(described_class.utf8(value)).to be_nil
    end
  end
end
