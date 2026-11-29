# frozen_string_literal: true

require "test_helper"
require "support/provider_helpers"

class ForkTest < Minitest::Test
  include ProviderHelpers

  def test_polls_on_its_own_in_a_forked_child
    start
    child = in_child do
      wait_until("the child to see the new file") { details.value == false }
      pollers
    end
    OpenFeature::SDK.shutdown
    @server.serve(revision(43) { it["flags"]["new-checkout"]["defaultVariant"] = "off" })
    assert_equal 1, child.value
  end

  def test_serves_the_held_flags_in_the_child_before_its_first_poll
    start
    @server.respond_with(500)
    child = in_child { [details.value, client.provider_status] }
    assert_equal [true, OpenFeature::SDK::ProviderState::READY], child.value
  end

  def test_revalidates_the_held_file_in_the_child
    start
    go, parent_done = IO.pipe
    child = in_child do
      go.read(1)
      sleep POLL * 5
    end
    OpenFeature::SDK.shutdown
    seen = @server.requests.size
    parent_done.write("x")
    child.value
    from_child = @server.requests.drop(seen)
    refute_empty from_child
    assert(from_child.all? { it.headers["if-none-match"] == FixtureServer.etag_of(FixtureServer::EXAMPLE) })
  end

  def test_reports_the_start_up_in_a_child_forked_while_starting
    @server.respond_with(500)
    watch("test")
    OpenFeature::SDK.set_provider(provider(timing: TIMING.merge(startup: 3)), domain: "test")
    wait_until("the first attempt") { @server.requests.any? }
    child = in_child do
      wait_until("Ready in the child") { client.provider_status == OpenFeature::SDK::ProviderState::READY }
      [details.value, pollers]
    end
    @server.serve(FixtureServer::EXAMPLE)
    assert_equal [true, 1], child.value
  end

  def test_leaves_a_shut_down_provider_stopped_in_the_child
    provider = start
    provider.shutdown
    child = in_child do
      sleep POLL * 5
      pollers
    end
    assert_equal 0, child.value
  end

  # The SDK detaches a provider it is replacing or shutting down before it calls shutdown, so a fork can land between.
  def test_leaves_a_provider_the_sdk_detached_stopped_in_the_child
    provider = start
    provider.send(:detach)
    child = in_child do
      sleep POLL * 5
      pollers
    end
    assert_equal 0, child.value
  end

  def test_keeps_one_poller_when_the_child_resumes_again
    start
    child = in_child do
      Satee::OpenFeature::Provider.resume_after_fork
      pollers
    end
    assert_equal 1, child.value
  end

  def test_marks_the_threads_it_starts_fork_safe_for_preloading_servers
    start
    started = Thread.list.select { ["satee-poller", "Timeout stdlib thread"].include?(it.name) }
    assert_equal ["Timeout stdlib thread", "satee-poller"], started.map(&:name).sort
    assert(started.all? { it.thread_variable_get(:fork_safe) })
  end

  def test_marks_the_timeout_watcher_the_child_starts_fork_safe
    start
    child = in_child do
      wait_until("the child's own Timeout watcher, marked fork safe") do
        Thread.list.any? { it.name == "Timeout stdlib thread" && it.thread_variable_get(:fork_safe) }
      end
      :marked
    end
    assert_equal :marked, child.value
  end

  def test_starts_nothing_in_the_child_for_a_provider_that_never_started
    provider
    child = in_child { pollers }
    assert_equal 0, child.value
  end

  def test_resumes_polling_after_daemonizing
    start
    daemon_pid, report_pid = IO.pipe
    child = in_child do
      Process.daemon(true, true)
      report_pid.puts(Process.pid)
      pollers
    end
    assert_equal 1, child.value
  ensure
    Process.kill(:KILL, Integer(daemon_pid.gets)) rescue nil if daemon_pid&.wait_readable(1) # standard:disable Style/RescueModifier
  end

  private

  Child = Struct.new(:pid, :reader) do
    def value
      raise "the child did not answer" unless reader.wait_readable(10)

      result = Marshal.load(reader.read) # standard:disable Security/MarshalLoad
      raise result if result.is_a?(Exception)

      result
    ensure
      reader.close
      Process.kill(:KILL, pid) rescue nil # standard:disable Style/RescueModifier
      Process.wait(pid) rescue nil # standard:disable Style/RescueModifier
    end
  end

  # The child reports through a pipe and leaves with exit!, so it never runs the parent's at_exit hooks or teardown.
  def in_child(&block)
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      result = begin
        block.call
      rescue Exception => error # rubocop:disable Lint/RescueException
        RuntimeError.new("#{error.class}: #{error.message}")
      end
      writer.write(Marshal.dump(result))
      writer.close
    ensure
      exit!(0)
    end
    writer.close
    Child.new(pid, reader)
  end

  def pollers = Thread.list.count { it.name == "satee-poller" && it.alive? }
end
