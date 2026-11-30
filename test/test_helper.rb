# frozen_string_literal: true

require "minitest/autorun"

# The SDK warns about its own code under -w; the warnings that matter here are this gem's.
verbose, $VERBOSE = $VERBOSE, nil
require "open_feature/sdk"
$VERBOSE = verbose

require "satee/open_feature"

# rbs/test hooks a class as its body closes, and a Data.define class has no body, so each one is reopened here.
# A Data class added to the gem goes unchecked until it joins this list.
if ENV["RBS_TEST_TARGET"]
  module Satee
    module OpenFeature
      class FlagSet; end

      class Fetcher
        class NotModified; end

        class Response; end
      end

      class Provider
        class Loaded; end

        class Unchanged; end

        class Refused; end

        class Failed; end

        class Episode; end
      end
    end
  end
end
