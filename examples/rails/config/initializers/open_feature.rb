# docs:start
require "satee/open_feature"

# Builds that boot the app without secrets, such as assets:precompile in a Docker image, skip Satee.
unless ENV["SECRET_KEY_BASE_DUMMY"]
  OpenFeature::SDK.configure do |config|
    config.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
  end
  at_exit { OpenFeature::SDK.shutdown }
end
# docs:end
