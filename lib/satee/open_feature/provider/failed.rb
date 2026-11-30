# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # A poll that brought no usable flags for a reason a later poll may clear, with the reason to log.
      Failed = Data.define(:reason, :ignored_file)
      private_constant :Failed
    end
  end
end
