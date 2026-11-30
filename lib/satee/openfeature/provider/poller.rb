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

        def initialize(transport:, clock:, poll_interval:, on_flags:, on_event:, log:)
          @transport = transport
          @clock = clock
          @poll_interval = poll_interval
          @on_flags = on_flags
          @on_event = on_event
          @log = log
          @status = :not_ready
          @error_reason = nil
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

            thread = Thread.new { run(started) }
            thread.name = "satee-flags"
            @thread = thread
          end
          started.pop
        end

        # Safe to call before #start, more than once, and from a thread still blocked in #start.
        def stop
          thread = @lock.synchronize do
            @stopped = true
            @thread
          end
          @mailbox.push(:stop)
          thread.join if thread && thread != Thread.current
        end

        private

        def run(started)
          @started = started
          @startup_deadline = @clock.now + STARTUP_WAIT
          request
          loop do
            case @mailbox.pop(next_deadline)
            in nil then fire_due_timers
            in [:response, id, result] then finish(result) if id == @request_id && @request_deadline
            in :stop then break
            end
          end
        ensure
          started.close
        end

        def next_deadline
          [@request_deadline, @startup_deadline, @next_poll].compact.min
        end

        def fire_due_timers
          now = @clock.now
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
          @transport.get(etag: @etag) { |result| @mailbox.push([:response, id, result]) }
        end

        def finish(result)
          @request_deadline = nil
          finished = @clock.now
          wait = retry_wait(result)
          outcome = apply(result)
          @poll_after = finished + delay(outcome, @poll_interval, wait)
          startup_deadline = @startup_deadline
          if startup_deadline && outcome == :failure
            retry_at = finished + delay(outcome, STARTUP_RETRY, wait)
            @next_poll = retry_at if retry_at < startup_deadline
          elsif startup_deadline
            end_startup
          else
            @next_poll = @poll_after
          end
        end

        def delay(outcome, usual, wait)
          backoff = [KEY_ERROR_INTERVAL, @poll_interval].max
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
          end
        rescue ArgumentError
          nil
        end

        def apply(result)
          case result
          in Transport::Response[status: 200, body:, etag:]
            accept(FlagFile.parse(body), etag)
          in Transport::Response[status: 304] if @flag_file
            succeed
          in Transport::Response[status: 404 | 403 => code]
            refuse(code)
          else
            fail_poll
          end
        rescue InvalidFlagFile
          fail_poll
        end

        def accept(flag_file, etag)
          held = @flag_file
          return fail_poll if held && flag_file.revision < held.revision

          begin
            @on_flags.call(flag_file)
          rescue
            return fail_poll
          end
          @flag_file = flag_file
          @etag = etag
          outcome = succeed
          changed = held && flag_file.changed_keys(held)
          if changed&.any?
            notify { @on_event.call(::OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED, {flags_changed: changed}) }
          end
          outcome
        end

        def succeed
          unless @status == :ready
            @log.recovered unless @status == :not_ready
            @error_reason = nil
            change_status(:ready, ::OpenFeature::SDK::ProviderEvent::PROVIDER_READY)
          end
          :success
        end

        def fail_poll
          if @status == :ready
            @log.stale
            change_status(:stale, ::OpenFeature::SDK::ProviderEvent::PROVIDER_STALE)
          end
          :failure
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
        rescue
          nil
        end
      end
    end
  end
end
