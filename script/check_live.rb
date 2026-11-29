# frozen_string_literal: true

# Reads the flag file for SATEE_SDK_KEY from Satee, then serves its first boolean flag through the provider.
require "satee/open_feature"

def fail_with(message)
  warn message
  exit 1
end

class PrintingLogger
  %i[debug info warn error].each { |level| define_method(level) { |line| puts "#{level}: #{line}" } }
end

base_url = ENV.fetch("SATEE_BASE_URL", Satee::OpenFeature::Provider::DEFAULT_BASE_URL)
begin
  key = Satee::OpenFeature::SdkKey.parse(ENV["SATEE_SDK_KEY"])
rescue Satee::OpenFeature::ConfigurationError => error
  fail_with(error.message)
end

begin
  response = Satee::OpenFeature::Fetcher.new(base_url:, path: key.flag_file_path).get(etag: nil, timeout: 10)
  fail_with("Satee answered HTTP #{response.status} for the #{key.hint}.") unless response.status == 200
  flag_set = Satee::OpenFeature::FlagFile.parse(response.body)
rescue Satee::OpenFeature::FlagFileError => error
  fail_with("Satee sent an unusable flag file for the #{key.hint} (#{error.message}).")
rescue => error
  fail_with("Could not reach Satee for the #{key.hint} (#{error.class}).")
end
puts "Read revision #{flag_set.revision} with #{flag_set.flags.size} flags."

OpenFeature::SDK.set_provider_and_wait(
  Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"], base_url:, logger: PrintingLogger.new)
)
first_key = flag_set.flags.find { |_, flag| flag["variants"].values.all? { [true, false].include?(it) } }&.first
details = first_key && OpenFeature::SDK.build_client.fetch_boolean_details(flag_key: first_key, default_value: false)
OpenFeature::SDK.shutdown
fail_with("The provider did not serve #{first_key} (#{details.error_code}).") if details&.error_code
puts(first_key ? "The provider serves #{first_key} as #{details.value}." : "The file has no boolean flags, so the provider was not checked.")
