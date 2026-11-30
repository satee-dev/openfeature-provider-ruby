# frozen_string_literal: true

module Satee
  module OpenFeature
    # Restarts polling in a forked child, which inherits the parent's providers but not their threads.
    # fork, Process.fork and IO.popen("-") fork through Process._fork, which returns 0 in the child; Process.daemon
    # forks without it.
    module ForkHook
      def _fork
        pid = super
        Provider.resume_after_fork if pid.zero?
        pid
      end

      def daemon(...)
        result = super
        Provider.resume_after_fork
        result
      end
    end
  end
end
