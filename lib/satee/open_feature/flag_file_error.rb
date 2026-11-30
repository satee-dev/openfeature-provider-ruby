# frozen_string_literal: true

module Satee
  module OpenFeature
    # Raised for a downloaded flag file the provider must not serve.
    class FlagFileError < Error; end
  end
end
