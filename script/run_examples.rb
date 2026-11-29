# frozen_string_literal: true

# Runs every example as a reader would, against the fixture server, and checks what it prints.
require "json"
require "timeout"
require_relative "../test/support/fixture_server"

SERVER = FixtureServer.new
ENV_FOR_EXAMPLES = {"SATEE_SDK_KEY" => FixtureServer::SDK_KEY, "SATEE_BASE_URL" => SERVER.base_url}.freeze
PRELOAD = ["-r", File.expand_path("../test/support/to_fixture_server.rb", __dir__)].freeze

class Example
  RUNNING = []

  # Some examples run until stopped, so a failed or interrupted run must not leave them behind.
  at_exit do
    RUNNING.each do |pid|
      Process.kill(:KILL, pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end

  def initialize(*args, env: {})
    @output = +""
    reader, writer = IO.pipe
    @pid = Process.spawn(ENV_FOR_EXAMPLES.merge(env), RbConfig.ruby, "-Ilib", *PRELOAD, *args, out: writer, err: writer)
    RUNNING << @pid
    writer.close
    @collector = Thread.new do
      loop { @output << reader.readpartial(4096) }
    rescue EOFError
      reader.close
    end
  end

  def wait_for(pattern, within: 20)
    deadline = now + within
    until @output.match?(pattern)
      raise "never printed #{pattern.inspect}; printed:\n#{@output}" if now > deadline

      sleep 0.02
    end
  end

  def signal(name) = Process.kill(name, @pid)

  def finish
    status = Timeout.timeout(20) { Process.wait2(@pid).last }
    RUNNING.delete(@pid)
    @collector.join(1)
    [status, @output]
  end

  def stop
    signal(:KILL)
    finish
  end

  private

  def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

def check(condition, message) = condition || abort(message)

checkout_off = JSON.parse(FixtureServer::EXAMPLE).tap do |file|
  file["metadata"]["revision"] = 43
  file["flags"]["new-checkout"]["defaultVariant"] = "off"
end

quickstart = Example.new("examples/quickstart.rb")
quickstart.wait_for(/new-checkout: true\n.*new-checkout: true\n/m)
quickstart.stop
puts "quickstart.rb serves new-checkout"

events = Example.new("examples/events.rb")
events.wait_for(/Satee provider is ready/)
SERVER.serve(JSON.generate(checkout_off))
events.wait_for(/Satee flags changed: new-checkout/)
SERVER.respond_with(404)
events.wait_for(/Satee flags are unavailable: SDK key no longer valid/)
events.stop
SERVER.serve(FixtureServer::EXAMPLE)
puts "events.rb reports Ready, a change and an Error"

shutdown = Example.new("examples/shutdown.rb")
shutdown.wait_for(/new checkout/)
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
shutdown.signal(:TERM)
status, output = shutdown.finish
check(status.success? && output.end_with?("stopped\n"), "shutdown.rb did not stop cleanly:\n#{output}")
check(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < 3, "shutdown.rb took more than 3 seconds to stop")
puts "shutdown.rb stops on SIGTERM"

initializer = "examples/rails/config/initializers/open_feature.rb"
boot = "load #{initializer.inspect}; " \
  'puts OpenFeature::SDK.build_client.fetch_boolean_value(flag_key: "new-checkout", default_value: false)'
status, output = Example.new("-e", boot).finish
check(status.success? && output == "true\n", "the Rails initializer did not load the flags:\n#{output}")
seen = SERVER.requests.size
status, output = Example.new("-e", boot, env: {"SECRET_KEY_BASE_DUMMY" => "1"}).finish
check(status.success? && output == "false\n" && SERVER.requests.size == seen,
  "the Rails initializer contacted Satee in a build without secrets:\n#{output}")
puts "the Rails initializer loads the flags, and skips Satee in a build without secrets"
