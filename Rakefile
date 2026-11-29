# frozen_string_literal: true

require "minitest/test_task"
require "standard/rake"

Minitest::TestTask.create

task default: %i[standard test]

RBS_OPTIONS = ["-I", "sig", *%w[openfeature-sdk forwardable singleton net-http timeout uri].flat_map { ["-r", it] }]

desc "Validate the signatures in sig/"
task "rbs:validate" do
  sh "rbs", *RBS_OPTIONS, "validate", verbose: false
end

desc "Run the tests with every call into the gem checked against its signatures"
task "rbs:test" do
  ENV["RUBYOPT"] = "#{ENV["RUBYOPT"]} -rrbs/test/setup"
  ENV["RBS_TEST_TARGET"] = "Satee::OpenFeature::*"
  ENV["RBS_TEST_RAISE"] = "true"
  ENV["RBS_TEST_LOGLEVEL"] = "error"
  ENV["RBS_TEST_OPT"] = RBS_OPTIONS.join(" ")
  Rake::Task[:test].invoke
end

desc "Read the flags for SATEE_SDK_KEY from Satee and serve one through the provider"
task "check:live" do
  ruby("-Ilib", "script/check_live.rb", verbose: false) { |ok, _| exit 1 unless ok }
end

desc "Run every example against the fixture server"
task :examples do
  ruby "-Ilib", "script/run_examples.rb", verbose: false
end
