# satee-openfeature-provider

An [OpenFeature](https://openfeature.dev) provider for reading [Satee](https://satee.dev) feature flags in Ruby.

It is under development and not released yet. It does not download flags yet, so every flag returns the default you
pass, with the error code `PROVIDER_NOT_READY`.

## Use

Set `SATEE_SDK_KEY` to the server key from the Setup page in Satee, then:

```ruby
require "open_feature/sdk"
require "satee/openfeature/provider"

OpenFeature::SDK.configure do |config|
  config.set_provider(Satee::OpenFeature::Provider.new)
end

flags = OpenFeature::SDK.build_client
flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
```

`Satee::OpenFeature::Provider.new(sdk_key: "...")` takes the key directly instead.

The key is checked when the provider is created. A missing key, a browser key (`satee_client_`), or anything other
than `satee_server_` followed by 24 base58 characters raises `Satee::OpenFeature::Provider::ConfigurationError`. Its
`category` is `:missing`, `:client_key` or `:invalid`, and its message never contains the key.

## How flags are read

Every Satee flag is boolean. Reading a flag is a lookup in memory and never waits on the network. Once flags have
loaded:

- A flag returns the value of its default variant, `on` (`true`) or `off` (`false`), with the reason `STATIC`.
- A flag that is not held returns the default you passed, with the error code `FLAG_NOT_FOUND`.
- A disabled flag returns the default you passed, with the reason `DISABLED` and no error code.
- Reading a flag with any getter other than `fetch_boolean_value` returns the default you passed, with the error code
  `TYPE_MISMATCH`.

## Ruby support

Ruby 3.4 or later, the versions `openfeature-sdk` supports.

## Development

CI runs these commands on Ruby 3.4 and 4.0. Run them the same way before opening a pull request:

```sh
git submodule update --init
bundle install
bundle exec standardrb
bundle exec rspec
bundle exec rbs collection install --frozen
bundle exec steep check
```

`bundle exec rake` runs Standard, RSpec and Steep in one go, once the RBS collection is installed.

`spec/conformance` is the [Satee provider conformance suite](https://github.com/satee-dev/openfeature-provider-conformance),
pinned to one commit. Its key vectors, path IDs and flag file fixtures run as part of RSpec.

## License

[MIT](LICENSE)
