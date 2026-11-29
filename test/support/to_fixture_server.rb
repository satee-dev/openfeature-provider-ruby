# frozen_string_literal: true

# Preloaded into every example by script/run_examples.rb. The examples leave base_url at its default, as a reader
# would, so this sends their requests to the fixture server. The runner reads what an
# example prints through a pipe, so output must not wait in a buffer.
require "open_feature/satee"

$stdout.sync = true
OpenFeature::Satee::Provider.prepend(Module.new do
  def initialize(**options) = super(**options, base_url: ENV.fetch("SATEE_BASE_URL"))
end)
