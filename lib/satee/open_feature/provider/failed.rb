# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      Failed = Data.define(:reason, :ignored_file)
      private_constant :Failed
    end
  end
end
