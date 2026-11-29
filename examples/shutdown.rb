require "open_feature/satee"

OpenFeature::SDK.configure do |config|
  config.set_provider_and_wait(OpenFeature::Satee::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
end
flags = OpenFeature::SDK.build_client

# docs:start
stopping = Thread::Queue.new
# A trap handler cannot take a lock, so it only signals; the main thread does the shutdown.
trap("TERM") { stopping.close }

until stopping.closed?
  on = flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
  puts(on ? "new checkout" : "old checkout")
  stopping.pop(timeout: 1)
end
OpenFeature::SDK.shutdown
puts "stopped"
# docs:end
