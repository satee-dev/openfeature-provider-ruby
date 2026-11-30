# frozen_string_literal: true

# Keeps every line logged at any level, and tells a line's category by the wording the provider's Log uses.
class RecordingLogger
  CATEGORIES = {
    /\ASatee flags did not load within the startup wait\./ => "not-ready",
    /\ASatee found no flags for the SDK key ending in / => "key-not-found",
    /\ASatee refused the flag request for the SDK key ending in / => "request-refused",
    /\ASatee flags could not be refreshed\./ => "stale",
    /\ASatee flags are current again\./ => "recovered",
    /\ASatee sent a flag file this provider cannot use: / => "file-rejected"
  }.freeze

  attr_reader :lines

  def initialize
    @lines = []
    @taken = 0
    @lock = Mutex.new
  end

  %i[debug info warn error].each do |level|
    define_method(level) { |message| @lock.synchronize { @lines << [level, message] } }
  end

  # The [level, category] of each line at info or above since the last call. A line that matches no category is
  # returned as [level, message], so a spec shows it rather than dropping it.
  def take_categories
    taken = @lock.synchronize { @lines[@taken..].tap { @taken = @lines.size } }
    taken.filter_map do |level, message|
      [level, CATEGORIES.find { |pattern, _| pattern.match?(message) }&.last || message] unless level == :debug
    end
  end
end
