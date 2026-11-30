# satee-openfeature-provider

An [OpenFeature](https://openfeature.dev) provider for reading [Satee](https://satee.dev) feature flags in Ruby.

## Install

```sh
bundle add satee-openfeature-provider
```

It depends on `openfeature-sdk`, which Bundler installs with it.

## Use

Set `SATEE_SDK_KEY` to the key from the Setup page in Satee, then:

```ruby
require "satee/open_feature"

OpenFeature::SDK.configure do |config|
  config.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
end

flags = OpenFeature::SDK.build_client
on = flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
```

Every Satee flag is boolean. Reading a flag is a lookup in memory and never waits on the network, so it is safe from
any thread.

[`examples/`](examples) has runnable versions of this snippet, of event handlers, of shutting down on `SIGTERM`, and
of a Rails initializer.

## Options

| Option           | Default                          | Meaning                                                                                                  |
| ---------------- | -------------------------------- | -------------------------------------------------------------------------------------------------------- |
| `sdk_key:`       | required                         | the server key from the Setup page, with its `satee_server_` prefix                                      |
| `poll_interval:` | `5`                              | seconds between polls; values below `1` are raised to `1`                                                |
| `base_url:`      | `https://flags.satee.dev`        | another host, such as a local server in tests                                                            |
| `logger:`        | warnings and errors to `$stderr` | an object with `debug`, `info`, `warn` and `error`, such as `Rails.logger`                               |

The SDK key is for server code only. Never ship it in browser code: anyone who has it can read every flag.

A missing key, or one that is not `satee_server_` followed by the 24-character secret, raises
`Satee::OpenFeature::ConfigurationError` from `Provider.new`, and so does a browser key (`satee_client_`). That is the
only time the provider raises: a wrong key is a deployment mistake, and it is best caught at boot.

## How it behaves

The provider downloads your flag file at start and then checks it every `poll_interval` seconds on a background
thread. A check that finds no change costs one small request. A change made in Satee reaches the file about a second
later, so the poll interval is what your app waits for.

- **At start**, `set_provider_and_wait` returns as soon as the first file loads, trying once a second for up to 5
  seconds. A `404` or `403` ends the wait at once. It never raises.
- **When flags change**, the provider swaps in the new set at once and emits `PROVIDER_CONFIGURATION_CHANGED` with
  the keys of the flags that changed. An evaluation sees the old set or the new one, never a mix.
- **A file that fails its checks** is ignored, and the flags already loaded stay in place. That includes broken JSON,
  a flag whose default is not one of its variants, an older revision, targeting rules, and a file over 4 MiB. Each
  such file is logged once as a warning, and it counts as a failed poll.
- **A flag that is not in the file** returns the default you passed, with the error code `FLAG_NOT_FOUND`. Asking for
  a flag as anything other than a boolean returns your default with `TYPE_MISMATCH`.

### When Satee cannot be reached

The provider keeps serving the last good flags it has, keeps trying, and tells you through events. Each problem is
reported once, when it starts, not on every failed poll.

- **Nothing loaded within 5 seconds of start**: `set_provider_and_wait` returns anyway, with the provider in the
  `ERROR` state and a `PROVIDER_ERROR` event carrying "Could not load flags yet". Every flag returns the default you
  passed, with `PROVIDER_NOT_READY`. Polling carries on at the normal interval. A handler added after the failure
  gets the SDK's replay of the event, message included.
- **No successful poll for 60 seconds** after flags were loaded: on the first failed poll 60 seconds or more after the
  last successful one, the provider emits `PROVIDER_STALE` with "Could not refresh flags; serving the last good
  values", and keeps serving them. It does not emit `PROVIDER_STALE` while an error is already reported.
- **The key is not found (`404`)**: the provider emits `PROVIDER_ERROR` with "SDK key not found. Check SATEE_SDK_KEY."
  if no flags were loaded yet, or "SDK key no longer valid" if they were. Loaded flags keep being served; with none,
  every flag returns `PROVIDER_NOT_READY`. Polling slows to once a minute, or to `poll_interval` if that is longer.
- **The request is refused (`403`)**: the same, with "Request refused (403). Check SATEE_SDK_KEY and the base URL." A
  firewall between your app and Satee can also cause this.
- **Any successful poll** afterwards, including one that finds no change, emits `PROVIDER_READY` and returns polling
  to the normal interval.

The provider never enters the fatal state, so a key that starts working again needs no restart. A redirect is not
followed: it counts as a failed poll.

It logs each error at `error`, each stale report and each ignored file at `warn`, a recovery at `info`, and every
other failed poll at `debug`, except repeated `404` and `403` responses, which are not logged again. The default
logger prints only warnings and errors. Log lines name a key by its last four characters and never include the key or
the file URL. If the logger you pass raises, the provider says so once on `$stderr`, naming the error class, and
sends its lines there from then on, warnings and errors only.

[`examples/events.rb`](examples/events.rb) shows a handler for each of these events.

### What sees the request

The provider uses `Net::HTTP`, so it honours `https_proxy` and `http_proxy`, and an APM agent that instruments
`Net::HTTP` may record the request URL. That URL holds a hash of the key, not the key, but anyone who has it can read
your flags. Keep `base_url` on `https` so the path is not readable on the wire.

## Rails

Put the provider in an initializer:

```ruby
# config/initializers/open_feature.rb
require "satee/open_feature"

# Builds that boot the app without secrets, such as assets:precompile in a Docker image, skip Satee.
unless ENV["SECRET_KEY_BASE_DUMMY"]
  OpenFeature::SDK.configure do |config|
    config.set_provider_and_wait(Satee::OpenFeature::Provider.new(sdk_key: ENV["SATEE_SDK_KEY"]))
  end
  at_exit { OpenFeature::SDK.shutdown }
end
```

Pass `logger: Rails.logger` to send the provider's lines to the Rails log. While Satee is unreachable, booting waits
for the start-up window, about 5 seconds, and then goes on with defaults. To boot without waiting, use
`config.set_provider` instead: flags return their defaults until the first file loads.

- **Forking servers** need no hooks. A process forked from one that runs the provider, such as a Puma worker under
  `preload_app!`, a Passenger smart-spawned process, a Sidekiq swarm process, or a process after `Process.daemon`,
  starts its own poller and serves the flags it inherited until its first poll. In such a child, register a new
  provider instance rather than calling `set_provider_and_wait` again with an inherited one that was still starting
  when the fork happened: the SDK would wait for an initialization that ended with the parent's thread.
- **Shutdown**: `OpenFeature::SDK.shutdown` stops the poller, waiting at most 0.2 seconds for a poll in flight and
  then stopping it, along with any event handler it is running. The poller does not hold the process open, so a
  process that exits without calling it also stops cleanly.

## Ruby support

Ruby 3.4 or later, with `openfeature-sdk` 0.8.1 or a later 0.8 release.

## Reading the file directly

The provider reads one JSON file per key, in the [flagd](https://flagd.dev) flag format, without targeting rules. The
URL holds a hash of the key, never the key itself: the first 32 hex characters of the SHA-256 of `satee-flags-v1:`
followed by the key without its `satee_server_` prefix. `/v1/` is the version of the file format. To see what your app
gets, copy the flag file URL from the Setup page in Satee:

```sh
curl "<flag file URL from the Setup page>"
```

Or build the URL from the key:

```sh
KEY="${SATEE_SDK_KEY#satee_server_}"
curl "https://flags.satee.dev/v1/$(printf 'satee-flags-v1:%s' "$KEY" | shasum -a 256 | cut -c1-32)/flags.json"
```

## Development

CI runs these on Ruby 3.4 and 4.0:

```sh
bundle exec rake standard
bundle exec rake test
bundle exec rake rbs:validate
bundle exec rake steep
bundle exec rake rbs:test
bundle exec rake examples
gem build satee-openfeature-provider.gemspec
```

Pull requests also get a review price from ProQuo, in a comment and a size label. Its `Review Price Tag` check fails
once a pull request passes about 400 effective lines; `.proquo.yml` sets which files count for less.

`bundle exec rake examples` runs every file in `examples/` against a local test server. To check a real key against
Satee, run `SATEE_SDK_KEY=... bundle exec rake check:live`: it prints the revision it read and the value the provider
serves, and names the key only by its last four characters. Set `SATEE_BASE_URL` to check against another host.

## Releasing

Pushing a tag `v<version>` on main, matching `Satee::OpenFeature::VERSION` in `lib/satee/open_feature/version.rb`, runs
`.github/workflows/publish.yml`. One job reruns the checks and builds the gem without any RubyGems credentials. A
second job, in the `rubygems` environment, pushes that exact gem through RubyGems trusted publishing, so no API key is
stored anywhere. The `rubygems` environment accepts only `v*` tags. The trusted publisher entry on rubygems.org names
this repository, `publish.yml` and the `rubygems` environment, so renaming any of them breaks publishing until the
entry is updated. Bump the version and merge it to main, then:

```sh
git tag v0.1.0
git push origin v0.1.0
```

Release notes go in the GitHub release for the tag.

## Versioning

The gem follows [semver](https://semver.org). While it is at 0.x, the minor number is the breaking one: a minor
release (`0.x.0`) may break the API, and a patch release (`0.x.y`) never does. Pin it with a pessimistic constraint
on the minor, such as `gem "satee-openfeature-provider", "~> 0.1.0"`. Read the
[release notes](https://github.com/satee-dev/openfeature-provider-ruby/releases) before a minor upgrade.

## License

[MIT](LICENSE)
