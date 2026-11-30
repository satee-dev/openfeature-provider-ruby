# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Every line the provider logs at info or above. A line names the key only by its last four characters, never
      # by the key, the path ID or the URL. A StandardError from the logger never reaches the polling thread, and the
      # line goes to standard error instead.
      class Log
        def initialize(logger, key_hint:)
          @logger = logger
          @key_hint = key_hint
        end

        def not_ready
          write(:error, "Satee flags did not load within the startup wait. Serving defaults and retrying.")
        end

        def key_not_found
          write(:error, "Satee found no flags for the SDK key ending in #{@key_hint} (HTTP 404). Check SATEE_SDK_KEY.")
        end

        def request_refused
          write(:error, "Satee refused the flag request for the SDK key ending in #{@key_hint} (HTTP 403).")
        end

        def stale
          write(:warn, "Satee flags could not be refreshed. Serving the flags last loaded.")
        end

        def recovered
          write(:info, "Satee flags are current again.")
        end

        def file_rejected(reason)
          write(:warn, "Satee sent a flag file this provider cannot use: #{reason}. Keeping the current flags.")
        end

        def poll_failed(reason)
          write(:debug, "Satee flag poll failed: #{reason}.")
        end

        def handler_failed(error)
          write(:warn, "A Satee provider event handler raised #{describe(error)}")
        end

        def defect(during, defect)
          write(:error, "The Satee provider failed while #{during}, which is a defect in it: #{defect.error_class}: #{defect.message}. Please report it.")
        end

        def retry_after_ignored(value)
          write(:debug, "Satee ignored a Retry-After that is neither seconds nor an HTTP date: #{value[0, 64].inspect}.")
        end

        def polling_stopped(error_class)
          write(:error, "Satee polling stopped on #{error_class}. Flags will not refresh in this process.")
        end

        def restart_failed(error)
          write(:error, "Satee flags will not refresh in this forked process: polling could not restart (#{describe(error)}).")
        end

        private

        def describe(error)
          "#{error.class}: #{error.message}"
        rescue
          "#{error.class} (its message raised)"
        end

        def write(level, message)
          case level
          in :debug then @logger.debug(message)
          in :info then @logger.info(message)
          in :warn then @logger.warn(message)
          in :error then @logger.error(message)
          end
        rescue => e
          fall_back(level, "#{message} (the logger raised #{e.class})")
        end

        def fall_back(level, message)
          $stderr.write("satee-openfeature #{level.upcase}: #{message}\n")
        rescue IOError, SystemCallError
          nil
        end
      end
    end
  end
end
