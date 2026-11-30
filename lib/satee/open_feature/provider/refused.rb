# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      Refused = Data.define(:status)
      private_constant :Refused
    end
  end
end
