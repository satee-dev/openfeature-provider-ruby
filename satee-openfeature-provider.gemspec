# frozen_string_literal: true

require_relative "lib/open_feature/satee/version"

Gem::Specification.new do |spec|
  spec.name = "satee-openfeature-provider"
  spec.version = OpenFeature::Satee::VERSION
  spec.authors = ["Satee"]
  spec.email = ["registry@satee.dev"]
  spec.summary = "OpenFeature provider for reading Satee feature flags in Ruby"
  spec.description = "Serves Satee feature flags to the OpenFeature Ruby SDK from memory, refreshing them in the " \
    "background, so flag evaluation never waits on the network."
  spec.homepage = "https://github.com/satee-dev/openfeature-provider-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/releases",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "LICENSE", "README.md"]

  # Earlier versions have a parser crash on malformed input (CVE-2025-27788), and the flag file comes off the network.
  spec.add_dependency "json", ">= 2.10.2"
  spec.add_dependency "openfeature-sdk", "~> 0.8.1"
end
