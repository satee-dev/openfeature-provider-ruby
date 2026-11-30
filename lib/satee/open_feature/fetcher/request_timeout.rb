# frozen_string_literal: true

require "timeout"

module Satee
  module OpenFeature
    class Fetcher
      # Any timeout of a flag file request, so callers handle one error instead of Net::HTTP's several.
      class RequestTimeout < Timeout::Error; end
    end
  end
end
