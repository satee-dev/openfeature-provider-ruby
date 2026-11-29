# frozen_string_literal: true

require "minitest/autorun"

# The SDK warns about its own code under -w; the warnings that matter here are this gem's.
verbose, $VERBOSE = $VERBOSE, nil
require "open_feature/sdk"
$VERBOSE = verbose

require "satee/open_feature"
