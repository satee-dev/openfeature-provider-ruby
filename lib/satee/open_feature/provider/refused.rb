# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # A poll the server refused with 403 or 404, which points at the SDK key or base URL rather than a passing fault.
      Refused = Data.define(:status)
      private_constant :Refused
    end
  end
end
