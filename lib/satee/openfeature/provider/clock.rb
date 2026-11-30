# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
      # Monotonic time for timers, wall time for HTTP dates, and mailboxes whose reads time out on monotonic time.
      class Clock
        def now
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        def wall_now
          Time.now
        end

        def mailbox
          Mailbox.new(self)
        end

        class Mailbox
          def initialize(clock)
            @clock = clock
            @queue = Thread::Queue.new
          end

          def push(message)
            @queue.push(message)
          end

          # Returns the next message, or nil once the deadline, if any, passes without one.
          def pop(deadline)
            @queue.pop(timeout: deadline && [deadline - @clock.now, 0].max)
          end
        end
      end
    end
  end
end
