# Releasing

For maintainers.

## Once, before the first release

1. Check that the name is still free on RubyGems and do a trademark search.
2. Turn on multi-factor authentication for GitHub and RubyGems.
3. Create the GitHub repository named in `jobguard.gemspec`, or change the URLs there.
4. Turn on private vulnerability reporting in the repository settings. SECURITY.md depends on it.
5. Create a GitHub environment called `release` with a required reviewer.
6. Add a [pending trusted publisher](https://guides.rubygems.org/trusted-publishing/) on RubyGems for the repository, the `release.yml` workflow and the `release` environment. No API key is stored anywhere.

## Every release

1. Check that the nightly CI run on `main` is green for every tuple in [adapter support](adapter-support.md). Update the tuples and `TESTED_VERSIONS` if they moved.
2. Set the version in `lib/jobguard/version.rb` and date the entry in `CHANGELOG.md`. List known limitations.
3. Run `bundle exec rake spec:acceptance` and `bundle exec rake benchmark` from a clean checkout. The benchmark must report no unexpected results.
4. Run `gem exec bundler-audit check --update`. Look at what goes into the package: `gem build jobguard.gemspec && tar tf jobguard-*.gem && gem spec jobguard-*.gem files`.
5. Merge, then tag the merge commit: `git tag v0.1.0.beta1 && git push origin v0.1.0.beta1`, with the version you set.
6. Approve the `release` environment when the checks are green. The workflow builds, publishes with a signed attestation, and keeps the gem and its `SHA256SUMS` as a build artifact.
7. Install the published gem in a fresh app and run the quickstart against it.
8. Publish the GitHub release with the changelog entry. Mark a beta as a pre-release.

## Do not release when

- a safe fixture fails or an unsafe one passes
- a safety or cleanup test fails
- there is an open critical security report
- a flaky test has no explanation

## Versions

Until 1.0, minor versions may break things, and the changelog says how. After 1.0, breaking the public API, the exit codes or the report format needs a major version and a migration note.

Supported Ruby and Rails versions follow what upstream still maintains. Dropping one that reached end of life is a minor release.

If a release is broken, publish a fixed patch version. Yank only for security problems or data loss.
