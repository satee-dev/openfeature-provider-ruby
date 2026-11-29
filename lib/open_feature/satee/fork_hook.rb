# frozen_string_literal: true

module OpenFeature
  module Satee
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

Process.singleton_class.prepend(OpenFeature::Satee::ForkHook)
