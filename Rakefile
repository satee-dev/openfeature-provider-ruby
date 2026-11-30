# frozen_string_literal: true

require "rspec/core/rake_task"
require "standard/rake"

RSpec::Core::RakeTask.new(:spec)

desc "Type-check lib against sig with Steep"
task :steep do
  sh "steep", "check"
end

task default: %i[standard spec steep]
