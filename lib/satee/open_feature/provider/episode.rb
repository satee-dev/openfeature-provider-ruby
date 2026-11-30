# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # The problem the provider is currently reporting, cleared by the next successful poll.
      Episode = Data.define(:kind, :message)
      private_constant :Episode
    end
  end
end
