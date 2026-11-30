# frozen_string_literal: true

module Satee
  module OpenFeature
    # Serves flags from memory and refreshes them on a background thread, so evaluation never waits on the network.
    class Provider
      include ::OpenFeature::SDK::Provider::EventEmitter

      DEFAULT_BASE_URL = "https://flags.satee.dev"
      DEFAULT_POLL_INTERVAL = 5
      REQUEST_TIMEOUT = 5
      SHUTDOWN_GRACE = 0.2
      TIMING = {min_poll: 1, startup: 5, startup_retry: 1, stale_after: 60, refused_poll: 60}.freeze
      REFUSED_MESSAGE = "Request refused (403). Check SATEE_SDK_KEY and the base URL."

      Loaded = Data.define(:changed)
      Unchanged = Data.define
      Refused = Data.define(:status)
      Failed = Data.define(:reason, :ignored_file)
      Episode = Data.define(:kind, :message)

      # One start of polling. A stopped run never polls or reports again, so a restart cannot leave two loops.
      class Run
        attr_reader :wakeup

        def initialize
          @wakeup = Thread::Queue.new
          @settled = false
        end

        def stop = @wakeup.close

        def stopped? = @wakeup.closed?

        def settled! = @settled = true

        def settled? = @settled
      end

      # Prints what an operator must see; debug and info stay quiet unless a logger is given.
      class StderrLogger
        def debug(*) = nil

        def info(*) = nil

        def warn(message) = $stderr.write("#{message}\n")

        def error(message) = $stderr.write("#{message}\n")
      end

      LIVE = ObjectSpace::WeakMap.new
      # Guards writers only: the fork child reads LIVE without it, since a lock a parent thread held at the fork stays
      # held in the child.
      LIVE_LOCK = Mutex.new

      private_constant :REQUEST_TIMEOUT, :SHUTDOWN_GRACE, :TIMING, :REFUSED_MESSAGE, :Run,
        :StderrLogger, :Loaded, :Unchanged, :Refused, :Failed, :Episode, :LIVE, :LIVE_LOCK

      # @api private
      # Threads do not survive a fork, so a child gets its own poller for every provider the parent was running.
      def self.resume_after_fork
        LIVE.keys.each(&:resume_polling)
      rescue
        nil
      end

      attr_reader :metadata

      def initialize(sdk_key:, poll_interval: DEFAULT_POLL_INTERVAL, base_url: DEFAULT_BASE_URL, logger: nil)
        key = SdkKey.parse(sdk_key)
        @hint = key.hint
        @fetcher = Fetcher.new(base_url:, path: key.flag_file_path)
        @logger = logger || StderrLogger.new
        @timing = timing
        @poll_interval = [poll_interval, @timing[:min_poll]].max
        @evaluator = StaticEvaluator.new
        @metadata = ::OpenFeature::SDK::Provider::ProviderMetadata.new(name: "Satee").freeze
        @held = nil
        @etag = nil
        @rejected = nil
        @last_success_at = nil
        @episode = nil
        @refused = false
        @run = nil
        @thread = nil
        @lifecycle = Mutex.new
      end

      def inspect = "#<#{self.class.name} #{@hint}>"

      def emits_lifecycle_events? = true

      # Runs the start-up attempts on the caller's thread, within the start-up window, and reports Ready or Error
      # before polling moves to a background thread. A shutdown meanwhile lets the request in flight finish unreported.
      # An init cut short, by the host's own timeout for one, still leaves a poller, which reports the start-up result.
      def init(_evaluation_context = nil)
        run = start
        return unless run

        settle(run, startup_attempts(run), at_startup: true)
        run.settled!
      ensure
        if run
          @lifecycle.synchronize do
            poll_in_background(run, starting: !run.settled?) if @run.equal?(run) && !run.stopped?
          end
        end
      end

      def shutdown = @lifecycle.synchronize { stop }

      # @api private
      # The child keeps the held flags and ETag, so it serves at once and its first poll can be a 304. A fork during
      # init lost the thread that would report the start-up result, so the child's poller reports it instead.
      def resume_polling
        forked_run = @run
        return if @thread&.alive? || forked_run.nil? || forked_run.stopped? || !configuration_attached?

        starting = !forked_run.settled?
        forked_run.stop
        run = @run = Run.new
        log(:info, "Satee: resumed polling for #{@hint} after a fork")
        poll_in_background(run, starting:)
      rescue => error
        log(:error, "Satee: could not resume polling for #{@hint} after a fork (#{error.class})")
      end

      def fetch_boolean_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :boolean, default_value, evaluation_context)

      def fetch_string_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :string, default_value, evaluation_context)

      def fetch_number_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :number, default_value, evaluation_context)

      def fetch_integer_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :integer, default_value, evaluation_context)

      def fetch_float_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :float, default_value, evaluation_context)

      def fetch_object_value(flag_key:, default_value:, evaluation_context: nil) =
        resolve(flag_key, :object, default_value, evaluation_context)

      private

      def timing = TIMING

      def resolve(flag_key, type, default_value, evaluation_context)
        held = @held
        unless held
          return ::OpenFeature::SDK::Provider::ResolutionDetails.new(
            value: default_value,
            reason: ::OpenFeature::SDK::Provider::Reason::ERROR,
            error_code: ::OpenFeature::SDK::Provider::ErrorCode::PROVIDER_NOT_READY,
            error_message: "Satee flags are not loaded yet"
          )
        end
        @evaluator.evaluate(held, flag_key:, type:, default_value:, evaluation_context:)
      end

      # The SDK detaches the provider before shutting it down, so a start that loses the race to a shutdown never polls.
      def start
        @lifecycle.synchronize do
          stop
          return unless configuration_attached?

          @episode = nil
          @refused = false
          LIVE_LOCK.synchronize { LIVE[self] = true }
          @run = Run.new
        end
      end

      def poll_in_background(run, starting:)
        spawn_poller do
          if starting
            settle(run, startup_attempts(run), at_startup: true)
            run.settled!
          end
          poll_until_stopped(run)
        end
      end

      def spawn_poller(&)
        thread = @thread = Thread.new(&)
        thread.name = "satee-poller"
        thread.thread_variable_set(:fork_safe, true)
      end

      def stop
        run, thread = @run, @thread
        run&.stop
        return unless thread && !thread.equal?(Thread.current)

        return if thread.join(SHUTDOWN_GRACE)

        thread.kill
        thread.join(SHUTDOWN_GRACE)
      end

      def poll_until_stopped(run)
        until run.stopped?
          run.wakeup.pop(timeout: @refused ? [@poll_interval, @timing[:refused_poll]].max : @poll_interval)
          break if run.stopped?

          settle(run, poll(run), at_startup: false)
        end
      end

      def startup_attempts(run)
        deadline = now + @timing[:startup]
        loop do
          attempt_at = now
          result = poll(run, timeout: (deadline - attempt_at).clamp(0.001, REQUEST_TIMEOUT))
          retry_at = [now, attempt_at + @timing[:startup_retry]].max
          case result
          in Failed
            return result if retry_at >= deadline || run.stopped?

            log_failed_poll(result)
            run.wakeup.pop(timeout: [retry_at - now, 0].max)
            return result if run.stopped?
          else
            return result
          end
        end
      end

      def settle(run, result, at_startup:)
        return if run.stopped?

        report(result, at_startup)
      rescue => error
        log(:error, "Satee: could not report a poll result for #{@hint} (#{error.class})")
      end

      def report(result, at_startup)
        case result
        in Loaded | Unchanged
          @last_success_at = now
          @refused = false
          if @episode || at_startup
            log(:info, "Satee: flags for #{@hint} are loading again") if @episode
            @episode = nil
            emit_event(::OpenFeature::SDK::ProviderEvent::PROVIDER_READY)
          end
          if !at_startup && (result in Loaded(changed: [_, *] => changed))
            emit_event(::OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED, flags_changed: changed)
          end
        in Refused(status:)
          @refused = true
          message = if status == 403 then REFUSED_MESSAGE
          elsif @held then "SDK key no longer valid"
          else "SDK key not found. Check SATEE_SDK_KEY."
          end
          begin_episode(:error, message)
        in Failed(reason:)
          log_failed_poll(result)
          unless @held
            begin_episode(:error, "Could not load flags yet", reason) if at_startup
            return
          end

          emit_event(::OpenFeature::SDK::ProviderEvent::PROVIDER_READY) if at_startup
          if now - @last_success_at >= @timing[:stale_after]
            begin_episode(:stale, "Could not refresh flags; serving the last good values", reason)
          end
        end
      end

      # An episode runs from the first failure to the next successful poll. A problem is not reported again while it
      # persists, and Stale never replaces an Error.
      def begin_episode(kind, message, reason = nil)
        episode = @episode
        return if episode && (kind == :stale || episode.message == message)

        @episode = Episode.new(kind:, message:)
        line = "Satee: #{message} (#{@hint}#{", #{reason}" if reason})"
        if kind == :error
          log(:error, line)
          emit_event(::OpenFeature::SDK::ProviderEvent::PROVIDER_ERROR, message:)
        else
          log(:warn, line)
          emit_event(::OpenFeature::SDK::ProviderEvent::PROVIDER_STALE, message:)
        end
      end

      def log_failed_poll(result)
        if result.ignored_file
          log(:warn, "Satee: ignored a flag file for #{@hint} (#{result.reason})")
        else
          log(:debug, "Satee: poll failed for #{@hint} (#{result.reason})")
        end
      end

      def poll(run, timeout: REQUEST_TIMEOUT)
        case @fetcher.get(etag: @etag, timeout:)
        in Fetcher::NotModified then Unchanged.new
        in Fetcher::Response(status: 200, etag:, body: String => body)
          held = @held
          next_set = FlagFile.parse(body, held_revision: held&.revision)
          return Failed.new(reason: "closed", ignored_file: false) if run.stopped?

          changed = held ? held.changed_keys(next_set) : next_set.flags.keys
          @last_success_at = now
          @held = next_set
          @etag = etag
          @rejected = nil
          Loaded.new(changed:)
        in Fetcher::Response(status: 403 | 404 => status) then Refused.new(status:)
        in Fetcher::Response(status:) then Failed.new(reason: "HTTP #{status}", ignored_file: false)
        end
      rescue => e
        reason = describe(e)
        ignored_file = e.is_a?(FlagFileError) && @rejected != (etag || reason)
        @rejected = etag || reason if ignored_file
        Failed.new(reason:, ignored_file:)
      end

      # Never the message of other errors: some name the host or the URL, and the URL carries the path id.
      def describe(error)
        return error.message if error.is_a?(FlagFileError) || error.is_a?(Fetcher::RequestTimeout)

        error.class.name.to_s
      end

      # A logger that raises must not cost the event that follows its line.
      def log(level, line)
        @logger.public_send(level, line)
      rescue => error
        fall_back_to_stderr(error, level, line) unless @logger.is_a?(StderrLogger)
      end

      def fall_back_to_stderr(error, level, line)
        @logger = StderrLogger.new
        @logger.error("Satee: the logger raised #{error.class}; provider lines go to stderr from now on")
        @logger.public_send(level, line)
      rescue
        nil
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
