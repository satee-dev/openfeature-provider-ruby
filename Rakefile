# frozen_string_literal: true

require "minitest/test_task"
require "yaml"
require "standard/rake"

Minitest::TestTask.create

task default: %i[standard test]

RBS_LIBRARIES = ["openfeature-sdk", *YAML.load_file("sig/manifest.yaml")["dependencies"].map { it["name"] }]
RBS_OPTIONS = ["-I", "sig", *RBS_LIBRARIES.flat_map { ["-r", it] }]

desc "Validate the signatures in sig/"
task "rbs:validate" do
  sh "rbs", *RBS_OPTIONS, "validate", verbose: false
end

desc "Run the tests with every call into the gem checked against its signatures"
task "rbs:test" do
  env = {
    "RUBYOPT" => "#{ENV["RUBYOPT"]} -rrbs/test/setup",
    "RBS_TEST_TARGET" => "Satee::OpenFeature::*",
    "RBS_TEST_RAISE" => "true",
    "RBS_TEST_LOGLEVEL" => "error",
    "RBS_TEST_OPT" => RBS_OPTIONS.join(" ")
  }
  saved = ENV.to_h.slice(*env.keys)
  ENV.update(env)
  Rake::Task[:test].reenable
  Rake::Task[:test].invoke
ensure
  env.each_key { ENV[it] = saved[it] }
end

desc "Type-check lib/ against the signatures"
task :steep do
  sh "steep", "check", verbose: false
end

desc "Read the flags for SATEE_SDK_KEY from Satee and serve one through the provider"
task "check:live" do
  ruby("-Ilib", "script/check_live.rb", verbose: false) { |ok, _| exit 1 unless ok }
end

desc "Run every example against the fixture server"
task :examples do
  ruby "-Ilib", "script/run_examples.rb", verbose: false
end
