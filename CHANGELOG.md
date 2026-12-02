Release notes are on [GitHub Releases](https://github.com/satee-dev/satee-openfeature-provider-ruby/releases).

## Unreleased

Release only once `flags.satee.dev` serves `/v2/` files and production has them: until then this release gets a `404`
for every key, reports `ERROR` and serves only your defaults.

### Added

- **Percentage rollouts.** A flag rolled out to a share of users is on for the targeting keys whose bucket is below
  the share, with the reason `TARGETING_MATCH`. Buckets come from the flag key and the targeting key, so a user gets
  the same answer every time, in every process and every Satee provider, each flag buckets on its own, and raising the
  share keeps everyone who already had the flag. A rollout is close to N% of users, not exactly N%.
- Without a targeting key, or with an empty one or one that is not a string, a rolled-out flag returns `false`, the
  `off` variant, with the reason `DEFAULT` and no error code, so a caller's default can't turn the rollout on for
  every keyless request. Pass `targeting_key` in the evaluation context; see the README for a Rails example.
- `PROVIDER_CONFIGURATION_CHANGED` also names an enabled flag whose rollout share changed, or that was rolled out or
  whose rollout ended.

### Changed

- **Reads the `/v2/` flag file** instead of `/v1/`. Releases before this one keep working on the `/v1/` file, but see a
  rolled-out flag as off for everyone.
- A flag file whose flag has any `targeting` other than a rollout to a share of users is still rejected as a whole.

Passes the Satee provider conformance suite v0.6.0.
