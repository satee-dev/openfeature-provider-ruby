# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      Episode = Data.define(:kind, :message)
      private_constant :Episode
    end
  end
end
