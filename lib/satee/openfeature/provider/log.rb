# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Every line the provider logs at info or above. A line names the key only by its last four characters, never
      # by the key, the path ID or the URL. A logger that raises never reaches the polling thread.
      class Log
        def initialize(logger, key_hint:)
          @logger = logger
          @key_hint = key_hint
        end

        def not_ready
          write { @logger.error("Satee flags did not load within the startup wait. Serving defaults and retrying.") }
        end

        def key_not_found
          write { @logger.error("Satee found no flags for the SDK key ending in #{@key_hint} (HTTP 404). Check SATEE_SDK_KEY.") }
        end

        def request_refused
          write { @logger.error("Satee refused the flag request for the SDK key ending in #{@key_hint} (HTTP 403).") }
        end

        def stale
          write { @logger.warn("Satee flags could not be refreshed. Serving the flags last loaded.") }
        end

        def recovered
          write { @logger.info("Satee flags are current again.") }
        end

        def file_rejected(reason)
          write { @logger.warn("Satee sent a flag file this provider cannot use: #{reason}. Keeping the current flags.") }
        end

        def poll_failed(reason)
          write { @logger.debug("Satee flag poll failed: #{reason}.") }
        end

        def handler_failed(error_class)
          write { @logger.debug("A Satee provider event handler raised #{error_class}.") }
        end

        private

        def write
          yield
        rescue StandardError, ScriptError
          nil
        end
      end
    end
  end
end
