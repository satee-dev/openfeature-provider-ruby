# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # The logger used when the host supplies none: info and above to standard error, debug discarded.
      class StderrLogger
        def debug(_message)
        end

        def info(message)
          write("INFO", message)
        end

        def warn(message)
          write("WARN", message)
        end

        def error(message)
          write("ERROR", message)
        end

        private

        def write(level, message)
          $stderr.write("satee-openfeature #{level}: #{message}\n")
        end
      end
    end
  end
end
