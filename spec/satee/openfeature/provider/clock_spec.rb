# frozen_string_literal: true

require_relative "../../../support/mailbox_contract"

RSpec.describe Satee::OpenFeature::Provider::Clock do
  subject(:clock) { described_class.new }

  def let_time_pass(seconds)
    sleep(seconds)
  end

  it "reads monotonic time" do
    expect(clock.now).to be_within(0.1).of(Process.clock_gettime(Process::CLOCK_MONOTONIC))
  end

  it "reads wall time" do
    expect(clock.wall_now).to be_within(1).of(Time.now)
  end

  it_behaves_like "a clock mailbox"
end
