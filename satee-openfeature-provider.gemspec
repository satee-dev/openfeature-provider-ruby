# frozen_string_literal: true

require_relative "lib/open_feature/satee/version"

Gem::Specification.new do |spec|
  spec.name = "satee-openfeature-provider"
  spec.version = OpenFeature::Satee::VERSION
  spec.authors = ["Satee"]
  spec.email = ["registry@satee.dev"]
  spec.summary = "OpenFeature provider for reading Satee feature flags in Ruby"
  spec.homepage = "https://github.com/satee-dev/openfeature-provider-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/releases",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "LICENSE", "README.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "json", ">= 2.10.2"
  spec.add_dependency "openfeature-sdk", ">= 0.8.1", "< 0.9"
end
