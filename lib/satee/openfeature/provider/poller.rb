# frozen_string_literal: true

require "time"

module Satee
  module OpenFeature
    class Provider
      # Keeps the flag file current on one thread, which owns every timer and status change. Responses reach it
      # through its mailbox, so it shares no state with the request threads or the host.
      class Poller
        STARTUP_WAIT = 5
        STARTUP_RETRY = 1
        REQUEST_TIMEOUT = 5
        KEY_ERROR_INTERVAL = 60
        IMF_FIXDATE = /\A(Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d{2} (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4} \d{2}:\d{2}:\d{2} GMT\z/
        private_constant :STARTUP_WAIT, :STARTUP_RETRY, :REQUEST_TIMEOUT, :KEY_ERROR_INTERVAL, :IMF_FIXDATE

        Rejection = Data.define(:etag, :reason)
        private_constant :Rejection

        def initialize(transport:, clock:, poll_interval:, on_flags:, on_event:, log:)
          @transport = transport
          @clock = clock
          @poll_interval = poll_interval
          @on_flags = on_flags
          @on_event = on_event
          @log = log
          @status = :not_ready
          @error_reason = nil
          @rejection = nil
          @flag_file = nil
          @etag = nil
          @request_id = 0
          @mailbox = clock.mailbox
          @stopped = false
          @lock = Mutex.new
        end

        # Blocks until startup ends: a file is accepted, the key is refused, or the startup wait runs out. Does
        # nothing once stopped.
        def start
          started = Thread::Queue.new
          @lock.synchronize do
            return if @stopped

            @started = started
            @startup_deadline = @clock.now + STARTUP_WAIT
            ForkRestart.track(self)
            @thread, @ended = spawn { run(started) }
          end
          started.pop
        end

        # Called in a forked child, where the polling thread did not survive. Carries on from the state the parent
        # held, on a new thread and without blocking, and sends again a request the parent had in flight. A child
        # that cannot start the thread reports ERROR, since its flags will no longer refresh.
        def restart_in_child
          return if @stopped || @thread == Thread.current

          @next_poll ||= @clock.now
          # If spawn fails, a stop must not wait on the parent's queue: its thread did not survive the fork, so
          # nothing would close it.
          @thread = @ended = nil
          @thread, @ended = spawn { serve }
        rescue => e
          @log.restart_failed(e)
          enter_error unless @status == :error
        end

        # Safe to call before #start, more than once, and from a thread still blocked in #start.
        def stop
          thread, ended = @lock.synchronize do
            @stopped = true
            ForkRestart.untrack(self)
            [@thread, @ended]
          end
          @mailbox.push(:stop)
          ended.pop if ended && thread != Thread.current
        end

        private

        # Thread#join would raise again the exception that ended the thread, so stop waits for the queue to close
        # instead.
        def spawn(&)
          ended = Thread::Queue.new
          thread = Thread.new do
            reporting_death(&)
          ensure
            ended.close
          end
          thread.name = "satee-flags"
          [thread, ended]
        end

        # An exception that ends polling is not rescued: it still ends the thread and reaches Ruby's thread report.
        # The provider only stops claiming that its flags will refresh. Its message is not logged, as it may name the
        # flag file URL.
        def reporting_death
          yield
        ensure
          error = $!
          if error && !@stopped
            enter_error unless @status == :error
            @log.polling_stopped(error.class)
          end
        end

        def run(started)
          recovering { request }
          serve
        ensure
          started.close
        end

        def serve
          loop do
            message = @mailbox.pop(next_deadline)
            break if message == :stop

            recovering { handle(message) }
          end
        end

        def handle(message)
          case message
          in nil then fire_due_timers
          in [:response, id, result] then finish(result) if id == @request_id && @request_deadline
          end
        end

        # A defect in handling one message must not end polling, nor leave it waiting on a timer that never comes.
        # The poller reports ERROR and polls again on schedule; any response still in flight is dropped.
        def recovering
          yield
        rescue => e
          @log.defect("polling", Defect.from(e))
          @request_deadline = nil
          @poll_after = @clock.now + @poll_interval
          @next_poll = @startup_deadline ? @clock.now + STARTUP_RETRY : @poll_after
          enter_error unless @status == :error
          @started&.close unless @startup_deadline
        end

        def next_deadline
          [@request_deadline, @startup_deadline, @next_poll, @stale_deadline].compact.min
        end

        def fire_due_timers
          now = @clock.now
          go_stale if due?(@stale_deadline, now)
          end_startup if due?(@startup_deadline, now)
          finish(nil) if due?(@request_deadline, now)
          request if due?(@next_poll, now)
        end

        def due?(deadline, now)
          !deadline.nil? && deadline <= now
        end

        def request
          id = @request_id += 1
          @next_poll = nil
          @request_deadline = @clock.now + REQUEST_TIMEOUT
          @transport.get(etag: @etag, unwanted_etag: @rejection&.etag) { |result| @mailbox.push([:response, id, result]) }
        end

        def finish(result)
          @request_deadline = nil
          finished = @clock.now
          wait = retry_wait(result)
          outcome = apply(result)
          @stale_deadline = stale_at(finished) if outcome == :success
          @poll_after = finished + delay(outcome, @poll_interval, wait)
          startup_deadline = @startup_deadline
          if startup_deadline && outcome == :failure
            retry_at = finished + delay(outcome, STARTUP_RETRY, wait)
            @next_poll = (retry_at < startup_deadline) ? retry_at : @poll_after
          elsif startup_deadline
            end_startup
          else
            @next_poll = @poll_after
          end
        end

        # One failed poll can hold off the next success by the poll interval, a request timeout, the key-error
        # back-off and another request timeout. One more request timeout covers timers that fire late, so a single
        # failed poll never makes the provider stale.
        def stale_at(finished)
          finished + @poll_interval + key_error_backoff + 3 * REQUEST_TIMEOUT
        end

        def key_error_backoff
          [KEY_ERROR_INTERVAL, @poll_interval].max
        end

        def delay(outcome, usual, wait)
          backoff = key_error_backoff
          return backoff if outcome == :key_error

          (wait || 0).clamp(usual, backoff)
        end

        # Seconds a 429 or 503 asks the poller to wait, measured from when the response finished; nil when absent or
        # not a value the spec allows.
        def retry_wait(result)
          return unless result.is_a?(Transport::Response) && [429, 503].include?(result.status)

          value = result.retry_after or return
          case value
          when /\A\d+\z/ then value.to_i
          when IMF_FIXDATE then Time.httpdate(value) - @clock.wall_now
          else ignore_retry_after(value)
          end
        rescue ArgumentError
          ignore_retry_after(value.to_s)
        end

        def ignore_retry_after(value)
          @log.retry_after_ignored(value)
          nil
        end

        def apply(result)
          case result
          in Transport::Response[status: 200, body:, etag:]
            accept(body, etag)
          in Transport::Unread if (rejection = @rejection)
            fail_poll("the same file was rejected again: #{rejection.reason}")
          in Transport::Response[status: 304] if @flag_file
            succeed
          in Transport::Response[status: 404 | 403 => code]
            refuse(code)
          in Transport::Response[status:]
            fail_poll("HTTP #{status}")
          in Transport::Failure[error_class:]
            fail_poll(error_class.to_s)
          in Defect => defect
            @log.defect("requesting the flags", defect)
            fail_poll
          in nil
            fail_poll("no response within #{REQUEST_TIMEOUT} s")
          in _
            @log.defect("requesting the flags", Defect.new(error_class: result.class, message: "not a transport result"))
            fail_poll
          end
        end

        def accept(body, etag)
          flag_file = FlagFile.parse(body)
          held = @flag_file
          if held && flag_file.revision < held.revision
            return reject(etag, "revision #{flag_file.revision} is lower than the held revision #{held.revision}")
          end

          begin
            @on_flags.call(flag_file)
          rescue => e
            @log.defect("taking the flags", Defect.from(e))
            return fail_poll
          end
          @flag_file = flag_file
          @etag = etag
          @rejection = nil
          outcome = succeed
          changed = held && flag_file.changed_keys(held)
          if changed&.any?
            notify { @on_event.call(::OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED, {flags_changed: changed}) }
          end
          outcome
        rescue InvalidFlagFile => e
          reject(etag, e.message)
        end

        # Files are published one after another, so only the latest rejected one can be served again. Without an ETag
        # to tell files apart, the same reason twice in a row is taken as the same file.
        def reject(etag, reason)
          rejection = Rejection.new(etag:, reason:)
          if etag.nil? && rejection == @rejection
            @log.poll_failed("the same file was rejected again: #{reason}")
          else
            @log.file_rejected(reason)
            @rejection = rejection
          end
          fail_poll
        end

        def succeed
          unless @status == :ready
            @log.recovered unless @status == :not_ready
            @error_reason = nil
            change_status(:ready, ::OpenFeature::SDK::ProviderEvent::PROVIDER_READY)
          end
          :success
        end

        def fail_poll(reason = nil)
          @log.poll_failed(reason) if reason
          :failure
        end

        def go_stale
          @stale_deadline = nil
          return unless @status == :ready

          @log.stale
          change_status(:stale, ::OpenFeature::SDK::ProviderEvent::PROVIDER_STALE)
        end

        # A key error is logged even while in error for another reason, so the host learns the key is the problem.
        def refuse(code)
          enter_error unless @status == :error
          if @error_reason != code
            (code == 404) ? @log.key_not_found : @log.request_refused
          end
          @error_reason = code
          :key_error
        end

        def end_startup
          @startup_deadline = nil
          @next_poll = @poll_after unless @request_deadline
          if @status == :not_ready
            enter_error
            @log.not_ready
          end
          @started.close
        end

        def enter_error
          code = @flag_file ? ErrorCode::GENERAL : ErrorCode::PROVIDER_NOT_READY
          change_status(:error, ::OpenFeature::SDK::ProviderEvent::PROVIDER_ERROR, error_code: code)
        end

        def change_status(status, event, **details)
          @status = status
          notify { @on_event.call(event, details) }
        end

        # A host callback that raises must not stop the polling thread.
        def notify
          yield
        rescue => e
          @log.handler_failed(e)
        end
      end
    end
  end
end
