# satee-openfeature-provider

An [OpenFeature](https://openfeature.dev) provider for reading [Satee](https://satee.dev) feature flags in Ruby.
The full guide is in the [Satee docs](https://satee.dev/docs/ruby/).

The provider downloads your flags from Satee, keeps them in memory, and polls for changes in the background. Reading a
flag never waits on the network.

The SDK key is for server code only. Never ship it in browser code: anyone who has it can read every flag.

## Install

```sh
bundle add satee-openfeature-provider
```

This also installs [`openfeature-sdk`](https://github.com/open-feature/ruby-sdk), the API your code reads flags through.

## Quickstart

Set `SATEE_SDK_KEY` to the server key from the Setup page in Satee, then:

```ruby
require "satee/openfeature/provider"

OpenFeature::SDK.configure do |config|
  config.set_provider_and_wait(Satee::OpenFeature::Provider.new)
end

flags = OpenFeature::SDK.build_client
puts flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false)
```

Save it as `app.rb` and run it with `bundle exec ruby app.rb`. `set_provider_and_wait` returns once the flags have loaded or Satee refuses
the key, and after at most 5 seconds otherwise. It never raises because Satee is unreachable, and polling goes on in
the background.

## Options

```ruby
require "logger"

Satee::OpenFeature::Provider.new(
  sdk_key: ENV["SATEE_SDK_KEY"], # the default
  poll_interval: 5,              # seconds between polls (the default); values under 1 become 1
  logger: Logger.new($stdout)    # any object with debug, info, warn and error methods
)
```

The key is checked when the provider is created. A missing key, a browser key (`satee_client_`), or anything other
than `satee_server_` followed by 24 base58 characters raises `Satee::OpenFeature::Provider::ConfigurationError`. Its
`category` is `:missing`, `:client_key` or `:invalid`, and its message never contains the key.

Without a `logger`, lines at info and above go to standard error and debug lines are dropped. No line ever contains
the key, the path ID or the flag file URL; a line names the key only by its last four characters.

## How flags are read

Every Satee flag is boolean. Reading a flag is a lookup in memory. Once flags have loaded:

- A flag that is not rolled out returns the value of its default variant, `on` (`true`) or `off` (`false`), with the reason `STATIC`.
- A flag rolled out to a share of users returns `on` or `off` by the targeting key you pass, with the reason
  `TARGETING_MATCH`, or `off` with the reason `DEFAULT` without one. See [Percentage rollouts](#percentage-rollouts).
- A flag that is not held returns the default you passed, with the error code `FLAG_NOT_FOUND`.
- A disabled flag returns the default you passed, with the reason `DISABLED` and no error code.
- Reading an enabled flag with a getter other than `fetch_boolean_value` or `fetch_boolean_details` returns the default
  you passed, with the error code `TYPE_MISMATCH`.

Before any flags have loaded, every flag returns the default you passed, with the error code `PROVIDER_NOT_READY`.

## Percentage rollouts

A flag can be on for a share of your users, such as 10%. Pass a stable ID for the user, such as their account ID, as
the targeting key:

```ruby
context = OpenFeature::SDK::EvaluationContext.new(targeting_key: user.id.to_s)
flags.fetch_boolean_value(flag_key: "new-checkout", default_value: false, evaluation_context: context)
```

The provider hashes the flag key together with the targeting key into one of 100 buckets, and the flag is on for the
keys whose bucket is below the share. It works this out in memory, with no request. So:

- It is sticky. The same targeting key always gets the same answer for a flag, in every process, and in every Satee
  provider, whatever its language.
- Raising the share keeps every user who already had the flag on and adds more. Lowering it only turns users off.
- Each flag buckets on its own. Two flags at 10% are on for two different sets of users, not the same 10%.
- A rollout is close to N%, not exactly N%. Each key lands in a bucket by its hash, so of 10,000 users at 10%, about
  1,000 get the flag. With fewer users the count strays further.

The targeting key is hashed as its UTF-8 bytes, exactly as given. It isn't trimmed, case-folded or
Unicode-normalized, so `User-1` and `user-1` are two users. A key in another encoding is converted to UTF-8 first, so
the same text gets the same answer whatever encoding it is held in. A binary (`ASCII-8BIT`) key's bytes are read as
UTF-8. A key that is not valid text in its encoding counts as missing.

### Without a targeting key

When the targeting key is missing, empty, not a string or not valid text, a rolled-out flag returns `false`, the `off` variant, with
the reason `DEFAULT` and no error code, whatever default you passed. A number is not a string, so pass a numeric ID
with `to_s`. The flag doesn't return an error here because OpenFeature replaces the value with your default on an
error: a caller passing `default_value: true` would then turn a 10% rollout on for every request without a key.

Satee writes a flag at 0% as off and at 100% as on for everyone, so going from 99% to 100% turns the flag on for
callers without a key too.

### Rails

Pass the signed-in user's ID with every read. Signed-out visitors have no key, so they get `off`:

```ruby
class ApplicationController < ActionController::Base
  helper_method :feature_enabled?

  private

  def feature_enabled?(flag_key)
    context = OpenFeature::SDK::EvaluationContext.new(targeting_key: current_user&.id&.to_s)
    OpenFeature::SDK.build_client.fetch_boolean_value(flag_key:, default_value: false, evaluation_context: context)
  end
end
```

### Older releases

The provider reads the `/v2/` flag file, which carries rollouts. Older releases read the `/v1/` file, which Satee
still publishes. They keep working, but they see a rolled-out flag as off for everyone. Upgrade every app that reads
a rolled-out flag.

## Polling and changes

The provider polls every `poll_interval` seconds with the flag file's ETag, so an unchanged file costs a `304`. A new
file replaces the held flags all at once. A file with a lower revision than the one held is refused: the held flags
stay, and it counts as a failed poll (see [When Satee is down](#when-satee-is-down)).

When a new file changes flags, the provider emits `PROVIDER_CONFIGURATION_CHANGED` with the changed keys:

```ruby
OpenFeature::SDK.add_handler(OpenFeature::SDK::ProviderEvent::PROVIDER_CONFIGURATION_CHANGED, ->(details) {
  puts "Satee flags changed: #{details[:flags_changed].join(", ")}"
})
```

A key counts as changed when it was added or removed, was enabled or disabled, or is enabled and its default variant
changed, its rollout share changed, or it was rolled out or its rollout ended.

## When Satee is down

The provider never takes your app down. It keeps the last flags it loaded and keeps trying.

| What happens                                    | Flags served                     | Status  | Logged                         |
| ----------------------------------------------- | -------------------------------- | ------- | ------------------------------ |
| Flags do not load within 5 seconds of startup   | your defaults                    | `ERROR` | error, then info on recovery   |
| No poll succeeds for a while after flags loaded (below) | the flags last loaded      | `STALE` | warn, then info on recovery    |
| Satee answers `404` or `403` for the key        | the flags last loaded, if any    | `ERROR` | error naming the key's last four characters, then info on recovery |
| A poll after flags loaded brings a file the provider cannot use | the flags last loaded | unchanged | warn |
| An exception that is not a `StandardError` ends polling | the flags last loaded, if any | `ERROR` | error |
| A forked child cannot start polling             | the flags its parent held, if any | `ERROR` | error                          |

- One failed poll changes nothing. The provider turns `STALE` from `READY` once its flags are older than
  `poll_interval` + 60 seconds (or `poll_interval` if that is longer) + 15 seconds: 80 seconds at the default
  `poll_interval`. The flags' age counts from the end of the last poll that brought a file it accepted or a `304`, so
  a failed poll or a file the provider cannot use doesn't reset it. The provider doesn't wait for a poll to finish to
  notice. A provider in `ERROR` stays in `ERROR`.
- During startup a failed request is retried every second.
- After a `404` or `403`, polling slows to once a minute, or to `poll_interval` if that is longer, until the key works
  again. A key that starts working needs no restart.
- A `429` or `503` with `Retry-After` (seconds or an HTTP date) delays the next poll by that much, up to the same
  limit.
- Each request is abandoned after 5 seconds.
- The status changes emit `PROVIDER_READY`, `PROVIDER_STALE` and `PROVIDER_ERROR`. `PROVIDER_ERROR` carries the error
  code `PROVIDER_NOT_READY` while no flags are held, and `GENERAL` while held flags are served.

Every other failed poll is logged at debug only, and so is a `Retry-After` that is neither seconds nor an HTTP date.

An error that no server or network causes, such as a `NoMethodError`, is a defect in the provider. It is logged at
error with its class and message, and polling continues. A defect while requesting or taking the flags counts as a
failed poll. One anywhere else in polling reports `ERROR` until a poll succeeds. Please report either.

An exception that is not a `StandardError`, such as `LoadError` or `SystemStackError`, raised while the provider
handles a response or calls your code ends polling for good. The provider reports `ERROR` and logs at error that its
flags will no longer refresh, naming the exception's class. The exception still ends the thread, so Ruby reports it
as usual, but shutting the provider down or replacing it with another does not raise it a second time. One raised
while requesting ends only that request, which counts as a failed poll.

A `StandardError` from your own code does not stop polling either:

- A `logger` that raises loses no line: the line goes to standard error instead, followed by the class of the
  logger's error.
- The OpenFeature SDK catches an error raised by a handler you add with `add_handler` and logs it to its own logger,
  so set one, for example `OpenFeature::SDK.logger = Rails.logger`. Without it, the SDK drops the error. An error
  that still reaches the provider while it emits an event is logged at warn with its class and message.

## Rails

```ruby
# config/initializers/satee.rb
if ENV["SATEE_SDK_KEY"].present?
  OpenFeature::SDK.configure do |config|
    config.set_provider_and_wait(Satee::OpenFeature::Provider.new(logger: Rails.logger))
  end
end
```

Without a provider, OpenFeature returns your defaults, so environments with no key (tests, asset builds) boot and run
without Satee. When Satee cannot be reached, boot waits up to 5 seconds, then continues on your defaults.

## Forking servers and job runners

Nothing to set up on Linux; on macOS, see [below](#macos). After a fork, the child process keeps polling on its own:
it starts from the flags its parent held and carries on, without waiting for a new startup. This covers Puma in
cluster mode, Solid Queue's workers, and `fork` or `Process.daemon` in your own scripts. Sidekiq runs in one process,
where every thread shares the provider.

When Puma preloads the app, which it does by default with more than one worker, the initializer runs once in the
master and the master keeps polling too.

The provider looks up `flags.satee.dev` on a background thread, and Ruby makes `fork` wait for any lookup still
running. If the system DNS resolver hangs, a fork, such as Puma booting its workers, can wait until the resolver gives
up, even after the provider has abandoned the request at 5 seconds. A responsive resolver avoids this.

### macOS

On macOS, a forked child can crash with a segmentation fault or an abort when it looks up a host name. The crash is
inside the system resolver (`getaddrinfo` calling into Network.framework), and the crash report says `crashed on
child side of fork pre-exec`. This is a documented macOS limitation: `man 2 fork` says system frameworks are unsafe in
a forked child until it calls `exec`, Apple [does not support `getaddrinfo`
there](https://developer.apple.com/forums/thread/834537), and Ruby, which resolves names through it, [closed it as a
third-party issue](https://bugs.ruby-lang.org/issues/21790). Neither the provider nor Ruby can prevent it. It has been
seen on macOS 26 and later, in children whose parent had looked up names before the fork, as a parent with the
provider set does on every poll. It does not happen on every fork.

So on macOS, don't fork a process that has the provider set. For a Rails app in development:

- Run Puma in single mode: no `workers` (or `workers 0`), and `WEB_CONCURRENCY` unset or `0`.
- If Solid Queue runs inside Puma (`plugin :solid_queue`), add `solid_queue_mode :async` to `config/puma.rb`
  (Solid Queue 1.3 or later), so it runs its workers on threads instead of forking them. Run `bin/jobs` as
  `bin/jobs --mode async`.

The initializer from [Rails](#rails) then works as it is. If you need Puma's cluster mode, add `preload_app! false` to
`config/puma.rb`, so the initializer runs in each worker after the fork instead of in the master before it. The master
then never looks up a name, so its workers don't start from a parent that did. This covers only Puma's workers: Solid
Queue's supervisor still loads the app and then forks, so keep Solid Queue in async mode.

## Shutdown

```ruby
OpenFeature::SDK.shutdown
```

This stops polling and returns once the polling thread has ended. It also removes every handler added with
`add_handler`. Call it where your process shuts down, such as `at_exit`. A process that exits without it ends
normally: the polling thread never keeps a process alive.

Setting a provider again while it is still set does nothing: OpenFeature starts a provider only once until it is shut
down or replaced. To start it over, call `OpenFeature::SDK.shutdown` and set it again, or create a new provider. Don't
call the provider's own `shutdown` while it is set: polling stops, but OpenFeature keeps serving its last flags and
reports nothing.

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

`spec/conformance` is the [Satee provider conformance suite](https://github.com/satee-dev/satee-openfeature-provider-conformance),
pinned to one commit. Every check in it runs as part of RSpec.

### Live check

Before a release, the owner checks the provider against `flags.satee.dev` with a real server key, once with a flag
that is enabled and not rolled out in that project, and once with a rolled-out flag and a targeting key. From a
checkout:

```sh
SATEE_SDK_KEY=<server key> bundle exec ruby -Ilib -e '
  require "satee/openfeature/provider"
  OpenFeature::SDK.configure { |config| config.set_provider_and_wait(Satee::OpenFeature::Provider.new) }
  context = OpenFeature::SDK::EvaluationContext.new(targeting_key: ARGV[1])
  details = OpenFeature::SDK.build_client.fetch_boolean_details(flag_key: ARGV.fetch(0), default_value: false, evaluation_context: context)
  puts [details.value, details.variant, details.reason, details.error_code].inspect
  OpenFeature::SDK.shutdown
' <flag key> [targeting key]
```

It passes when it prints the flag's value and variant with the reason `"STATIC"` and no error code, for example
`[true, "on", "STATIC", nil]`, and for the rolled-out flag with the reason `"TARGETING_MATCH"`, for example
`[false, "off", "TARGETING_MATCH", nil]`. Change the flag in Satee and run it again: the new value shows.

## License

[MIT](LICENSE)
