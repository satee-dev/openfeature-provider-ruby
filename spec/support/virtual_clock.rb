# frozen_string_literal: true

# A clock that moves only on #advance. Its mailboxes time out on virtual time, and #settle waits in real time until
# every mailbox's reader is blocked with nothing due, so a step's effects are complete when it returns.
class VirtualClock
  SETTLE_LIMIT = 5
  WALL_START = Time.utc(2026, 11, 30)

  attr_reader :now

  def wall_now
    WALL_START + @now + @wall_skew
  end

  # Moves wall time alone, the way a system clock adjustment does.
  def skew_wall(seconds)
    @wall_skew += seconds
  end

  def initialize
    @now = 0r
    @wall_skew = 0
    @lock = Monitor.new
    @changed = @lock.new_cond
    @mailboxes = []
  end

  def mailbox
    Mailbox.new(self, @lock, @changed).tap { |mailbox| @lock.synchronize { @mailboxes << mailbox } }
  end

  def advance(seconds)
    raise ArgumentError, "time only moves forward" if seconds.negative?

    target = (@now + seconds).rationalize(Rational(1, 1_000_000_000))
    @lock.synchronize do
      loop do
        wait_until_idle(expect_mailbox: false)
        due = @mailboxes.filter_map(&:deadline).select { |deadline| deadline > @now && deadline <= target }.min
        @now = due || target
        @changed.broadcast
        break unless due
      end
      wait_until_idle(expect_mailbox: false)
    end
  end

  def settle(expect_mailbox: false)
    @lock.synchronize { wait_until_idle(expect_mailbox:) }
  end

  class Mailbox
    attr_reader :deadline

    def initialize(clock, lock, changed)
      @clock = clock
      @lock = lock
      @changed = changed
      @messages = []
      @waiting = false
      @deadline = nil
      @reader = nil
    end

    def push(message)
      @lock.synchronize do
        @messages << message
        @changed.broadcast
      end
    end

    def pop(deadline)
      @lock.synchronize do
        @reader = Thread.current
        @waiting = true
        # Deadlines built from Float intervals are snapped to the nearest nanosecond, so they land exactly on the
        # Rational times #advance steps to.
        @deadline = deadline&.rationalize(Rational(1, 1_000_000_000))
        @changed.broadcast
        @changed.wait while @messages.empty? && (@deadline.nil? || @clock.now < @deadline)
        @messages.shift
      ensure
        @waiting = false
        @deadline = nil
      end
    end

    def raise_if_crashed
      @reader&.join if @reader&.status.nil?
    end

    def idle?(now)
      @reader&.status == false || (@messages.empty? && @waiting && (@deadline.nil? || @deadline > now))
    end
  end

  private

  def wait_until_idle(expect_mailbox:)
    give_up = Process.clock_gettime(Process::CLOCK_MONOTONIC) + SETTLE_LIMIT
    loop do
      @mailboxes.each(&:raise_if_crashed)
      break if (!expect_mailbox || @mailboxes.any?) && @mailboxes.all? { |mailbox| mailbox.idle?(@now) }
      raise "the provider did not settle" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > give_up

      @changed.wait(0.01)
    end
  end
end
