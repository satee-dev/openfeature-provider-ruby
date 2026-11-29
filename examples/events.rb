require "open_feature/satee"

# docs:start
events = OpenFeature::SDK::ProviderEvent

OpenFeature::SDK.add_handler(events::PROVIDER_READY, ->(_details) { puts "Satee provider is ready" })
OpenFeature::SDK.add_handler(events::PROVIDER_CONFIGURATION_CHANGED, lambda do |details|
  puts "Satee flags changed: #{details[:flags_changed].join(", ")}"
end)
OpenFeature::SDK.add_handler(events::PROVIDER_STALE, ->(details) { warn "Satee flags may be out of date: #{details[:message]}" })
OpenFeature::SDK.add_handler(events::PROVIDER_ERROR, ->(details) { warn "Satee flags are unavailable: #{details[:message]}" })
# docs:end

OpenFeature::SDK.configure do |config|
  config.set_provider_and_wait(OpenFeature::Satee::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
end

# Polling runs on a background thread that does not hold the process open, so wait here until stopped.
sleep
