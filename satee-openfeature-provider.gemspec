# frozen_string_literal: true

require_relative "lib/satee/openfeature/provider/version"

Gem::Specification.new do |spec|
  spec.name = "satee-openfeature-provider"
  spec.version = Satee::OpenFeature::Provider::VERSION
  spec.authors = ["Satee"]
  spec.email = ["registry@satee.dev"]

  spec.summary = "OpenFeature provider for Satee feature flags"
  spec.homepage = "https://github.com/satee-dev/satee-openfeature-provider-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.4"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/releases",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs", "README.md", "LICENSE", "CHANGELOG.md"]
  spec.require_paths = ["lib"]

  spec.add_dependency "json", ">= 2.13"
  spec.add_dependency "openfeature-sdk", "~> 0.8.1"
  spec.add_dependency "zeitwerk", "~> 2.7"
end
