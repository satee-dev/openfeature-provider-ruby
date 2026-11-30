# satee-openfeature-provider

An [OpenFeature](https://openfeature.dev) provider for reading [Satee](https://satee.dev) feature flags in Ruby.

It is under development and not released yet.

## Ruby support

Ruby 3.4 or later, the versions `openfeature-sdk` supports.

## Development

CI runs these commands on Ruby 3.4 and 4.0. Run them the same way before opening a pull request:

```sh
bundle install
bundle exec standardrb
bundle exec rspec
bundle exec rbs collection install --frozen
bundle exec steep check
```

`bundle exec rake` runs Standard, RSpec and Steep in one go, once the RBS collection is installed.

## License

[MIT](LICENSE)
