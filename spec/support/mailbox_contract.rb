# frozen_string_literal: true

# What the poller relies on from a clock's mailbox. Each clock supplies `clock` and `let_time_pass(seconds)`.
RSpec.shared_examples "a clock mailbox" do
  let(:mailbox) { clock.mailbox }

  def pop_on_thread(deadline)
    box = mailbox
    Thread.new { box.pop(deadline) }
  end

  it "returns a waiting message" do
    mailbox.push(:poll)

    expect(pop_on_thread(clock.now + 1).value).to eq(:poll)
  end

  it "returns a waiting message even when its deadline has passed" do
    mailbox.push(:poll)

    expect(pop_on_thread(clock.now - 1).value).to eq(:poll)
  end

  it "returns nil at once for a deadline already past" do
    reader = pop_on_thread(clock.now - 1)

    expect(reader.join(1)).not_to be_nil
    expect(reader.value).to be_nil
  end

  it "returns nil once its deadline passes without a message" do
    reader = pop_on_thread(clock.now + 0.1r)
    let_time_pass(0.1r)

    expect(reader.join(1)).not_to be_nil
    expect(reader.value).to be_nil
  end

  it "waits with no deadline until a message arrives" do
    reader = pop_on_thread(nil)
    let_time_pass(0.1r)

    expect(reader).to be_alive
    mailbox.push(:stop)
    expect(reader.value).to eq(:stop)
  end
end
