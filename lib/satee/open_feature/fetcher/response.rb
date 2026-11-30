# frozen_string_literal: true

module Satee
  module OpenFeature
    class Fetcher
      # body is nil for any status but 200.
      Response = Data.define(:status, :etag, :body)
    end
  end
end
