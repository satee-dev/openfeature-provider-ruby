# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Prints what an operator must see; debug and info stay quiet unless a logger is given.
      class StderrLogger
        def debug(*) = nil

        def info(*) = nil

        def warn(message) = $stderr.write("#{message}\n")

        def error(message) = $stderr.write("#{message}\n")
      end
      private_constant :StderrLogger
    end
  end
end
