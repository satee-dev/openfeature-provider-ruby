# frozen_string_literal: true

module Satee
  module OpenFeature
    class Fetcher
      # The flag file the held ETag already names: a 304, or a 200 that carries that ETag.
      NotModified = Data.define
    end
  end
end
