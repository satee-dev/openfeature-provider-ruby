# satee-openfeature-provider

An [OpenFeature](https://openfeature.dev) provider for reading [Satee](https://satee.dev) feature flags in Ruby.

## Development

CI runs these on Ruby 3.4 and 4.0:

```sh
bundle exec rake standard
bundle exec rake test
gem build satee-openfeature-provider.gemspec
```
