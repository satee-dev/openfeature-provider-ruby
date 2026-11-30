# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # A poll that found the held flags still current.
      Unchanged = Data.define
      private_constant :Unchanged
    end
  end
end
