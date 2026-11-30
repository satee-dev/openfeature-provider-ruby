# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Only the forking thread survives a fork, so a child would hold its parent's flags with nothing keeping them
      # current. Ruby calls Process._fork for every fork it makes except Process.daemon's, so hooking both lets each
      # started poller carry on in the child before the child runs anything else.
      module ForkRestart
        @pollers = ObjectSpace::WeakMap.new
        @lock = Mutex.new

        def self.track(poller)
          @lock.synchronize { @pollers[poller] = true }
        end

        def self.untrack(poller)
          @lock.synchronize { @pollers.delete(poller) }
        end

        # A poller that cannot restart must not break the host's fork.
        def self.restart_all
          @lock.synchronize { @pollers.keys }.each do |poller|
            poller.restart_in_child
          rescue StandardError, ScriptError
            nil
          end
        end

        module Hook
          def _fork
            pid = super
            ForkRestart.restart_all if pid.zero?
            pid
          end

          def daemon(...)
            super.tap { ForkRestart.restart_all }
          end
        end

        Process.singleton_class.prepend(Hook)
      end
    end
  end
end
