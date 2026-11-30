# frozen_string_literal: true

require_relative "virtual_clock"
require_relative "mailbox_contract"

RSpec.describe VirtualClock do
  subject(:clock) { described_class.new }

  let(:mailbox) { clock.mailbox }
  let(:received) { Thread::Queue.new }

  after { [@reader, *@readers].compact.each(&:kill) }

  def let_time_pass(seconds)
    clock.advance(seconds)
  end

  it_behaves_like "a clock mailbox"

  def read_until_stopped(&deadline)
    @reader = Thread.new do
      loop do
        message = mailbox.pop(deadline.call)
        received << [clock.now, message]
        break if message == :stop
      end
    end
    clock.settle(expect_mailbox: true)
  end

  def drained
    Array.new(received.size) { received.pop }
  end

  it "moves only when advanced" do
    expect(clock.now).to eq(0)
    clock.advance(1.5r)
    expect(clock.now).to eq(1.5r)
  end

  it "times a reader out at each deadline it passes, in order" do
    read_until_stopped { clock.now + 2 }
    clock.advance(5)

    expect(drained).to eq([[2, nil], [4, nil]])
    expect(clock.now).to eq(5)
  end

  it "does not time a reader out before its deadline" do
    read_until_stopped { clock.now + 2 }
    clock.advance(1.999r)

    expect(drained).to be_empty
  end

  it "settles once a pushed message has been handled" do
    read_until_stopped { nil }
    mailbox.push(:poll)
    clock.settle

    expect(drained).to eq([[0, :poll]])
  end

  it "settles once a reader has finished" do
    read_until_stopped { nil }
    mailbox.push(:stop)
    clock.settle

    expect(@reader.join(0)).not_to be_nil
  end

  it "settles once a reader has finished, even with messages it never read" do
    read_until_stopped { nil }
    mailbox.push(:stop)
    mailbox.push(:late)
    clock.settle

    expect(@reader.join(0)).not_to be_nil
  end

  it "fires deadlines built from Float intervals on the exact step" do
    read_until_stopped { clock.now + 0.1 }
    clock.advance(3/10r)

    expect(drained.map(&:first)).to eq([1/10r, 2/10r, 3/10r])
  end

  it "refuses to move backwards" do
    expect { clock.advance(-1) }.to raise_error(ArgumentError)
  end

  it "times readers of several mailboxes out in deadline order" do
    @readers = {a: 3, b: 2}.map do |label, period|
      box = clock.mailbox
      Thread.new { loop { received << [clock.now, label] if box.pop(clock.now + period).nil? } }
    end
    clock.settle(expect_mailbox: true)
    clock.advance(5)

    expect(drained).to eq([[2, :b], [3, :a], [4, :b]])
  end

  it "raises the error that ended a reader instead of settling" do
    @reader = Thread.new do
      Thread.current.report_on_exception = false
      mailbox.pop(nil)
      raise "poller crashed"
    end
    clock.settle(expect_mailbox: true)
    mailbox.push(:poll)

    expect { clock.settle }.to raise_error(RuntimeError, "poller crashed")
  end
end
