# frozen_string_literal: true

require "open_feature/sdk"
require "uri"
require "zeitwerk"

module Satee
  module OpenFeature
    class Provider
      # The loader owns only this class's directory, so it never claims the Satee or
      # Satee::OpenFeature namespaces another gem may also define.
      loader = Zeitwerk::Loader.new
      loader.tag = "satee-openfeature-provider"
      loader.inflector = Zeitwerk::GemInflector.new(__FILE__)
      loader.push_dir("#{__dir__}/provider", namespace: self)
      loader.setup

      include ::OpenFeature::SDK::Provider::EventEmitter

      NAME = "Satee"
      HOST = "flags.satee.dev"
      DEFAULT_POLL_INTERVAL = 5
      MIN_POLL_INTERVAL = 1

      ResolutionDetails = ::OpenFeature::SDK::Provider::ResolutionDetails
      ErrorCode = ::OpenFeature::SDK::Provider::ErrorCode
      Reason = ::OpenFeature::SDK::Provider::Reason
      private_constant :NAME, :HOST, :DEFAULT_POLL_INTERVAL, :MIN_POLL_INTERVAL, :ResolutionDetails, :ErrorCode, :Reason

      attr_reader :metadata

      # poll_interval is in seconds; a value under one second is raised to one. logger: takes any object with debug,
      # info, warn and error methods that accept a string. clock: and transport: are seams for tests.
      def initialize(sdk_key: ENV["SATEE_SDK_KEY"], poll_interval: DEFAULT_POLL_INTERVAL, logger: StderrLogger.new, clock: Clock.new, transport: Transport)
        @sdk_key = SdkKey.new(sdk_key)
        @poll_interval = [poll_interval, MIN_POLL_INTERVAL].max
        @log = Log.new(logger, key_hint: @sdk_key.hint)
        @clock = clock
        @transport = transport
        @metadata = ::OpenFeature::SDK::Provider::ProviderMetadata.new(name: NAME).freeze
        @flag_file = nil
        @poller = nil
        @lock = Mutex.new
      end

      # Called by the SDK when the provider is set. Returns once flags load, the key is refused, or five seconds pass;
      # polling goes on in the background either way.
      def init(_evaluation_context = nil)
        poller, replaced = @lock.synchronize do
          # The SDK detaches a provider before shutting it down, so an init that runs after its shutdown must not poll.
          return unless configuration_attached?

          replaced = @poller
          @poller = build_poller
          [@poller, replaced]
        end
        replaced&.stop
        @flag_file = nil
        poller.start
      end

      def shutdown
        poller = @lock.synchronize { @poller.tap { @poller = nil } }
        poller&.stop
      end

      # The provider reports READY, STALE and ERROR itself, so the SDK must not infer them from #init returning.
      def emits_lifecycle_events?
        true
      end

      def fetch_boolean_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :boolean, evaluation_context)
      end

      def fetch_string_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :string)
      end

      def fetch_number_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :number)
      end

      def fetch_integer_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :integer)
      end

      def fetch_float_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :float)
      end

      def fetch_object_value(flag_key:, default_value:, evaluation_context: nil)
        resolve(flag_key, default_value, :object)
      end

      private

      def build_poller
        Poller.new(
          transport: @transport.new(
            URI::HTTPS.build(host: HOST, path: "/v2/#{@sdk_key.path_id}/flags.json"),
            user_agent: "satee-openfeature-ruby/#{VERSION}"
          ),
          clock: @clock,
          poll_interval: @poll_interval,
          on_flags: ->(flag_file) { replace_flags(flag_file) },
          on_event: ->(event, details) { emit_event(event, details) },
          log: @log
        )
      end

      # The one way held flags change. An evaluation reads whichever file was held when it started.
      def replace_flags(flag_file)
        @flag_file = flag_file
      end

      def resolve(flag_key, default_value, type, evaluation_context = nil)
        flag_file = @flag_file
        return error(default_value, ErrorCode::PROVIDER_NOT_READY, "Flags have not loaded yet") unless flag_file

        flag = flag_file.flags[flag_key]
        return error(default_value, ErrorCode::FLAG_NOT_FOUND, "Flag #{flag_key.inspect} was not found") unless flag

        return ResolutionDetails.new(value: default_value, reason: Reason::DISABLED) unless flag.enabled
        unless type == :boolean
          return error(default_value, ErrorCode::TYPE_MISMATCH, "Flag #{flag_key.inspect} is a boolean, not #{type}")
        end

        share = flag.share
        return ResolutionDetails.new(value: flag.value, variant: flag.variant, reason: Reason::STATIC) unless share

        roll_out(flag_key, share, evaluation_context&.targeting_key)
      end

      # A caller without a usable key gets off, not an error: an error code would make the SDK serve the caller's
      # default, which would switch the rollout on for every keyless caller that passes true.
      def roll_out(flag_key, share, targeting_key)
        key = TargetingKey.utf8(targeting_key)
        return ResolutionDetails.new(value: false, variant: "off", reason: Reason::DEFAULT) unless key

        variant = (Bucket.of(flag_key, key) < share) ? "on" : "off"
        ResolutionDetails.new(value: variant == "on", variant:, reason: Reason::TARGETING_MATCH)
      end

      def error(default_value, code, message)
        ResolutionDetails.new(value: default_value, reason: Reason::ERROR, error_code: code, error_message: message)
      end
    end
  end
end
