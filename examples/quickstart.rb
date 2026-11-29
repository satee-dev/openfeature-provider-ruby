# docs:start
require "satee/open_feature"

OpenFeature::SDK.configure do |config|
  config.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
end

flags = OpenFeature::SDK.build_client
loop do
  puts "new-checkout: #{flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false)}"
  sleep 2
end
# docs:end
