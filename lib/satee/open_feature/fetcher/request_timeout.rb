# frozen_string_literal: true

require "timeout"

module Satee
  module OpenFeature
    class Fetcher
      class RequestTimeout < Timeout::Error; end
    end
  end
end
