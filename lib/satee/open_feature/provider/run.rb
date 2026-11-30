# frozen_string_literal: true

module Satee
  module OpenFeature
    class Provider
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
      private_constant :Run
    end
  end
end
