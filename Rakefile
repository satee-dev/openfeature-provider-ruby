# frozen_string_literal: true

require "minitest/test_task"
require "standard/rake"

Minitest::TestTask.create

task default: %i[standard test]

desc "Read the flags for SATEE_SDK_KEY from Satee and serve one through the provider"
task "check:live" do
  ruby("-Ilib", "script/check_live.rb", verbose: false) { |ok, _| exit 1 unless ok }
end

desc "Run every example against the fixture server"
task :examples do
  ruby "-Ilib", "script/run_examples.rb", verbose: false
end
