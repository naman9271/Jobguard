# Contributing

Thanks for taking a look. Bug reports with a small job that reproduces the problem are the most useful thing you can send.

## Setup

You need Docker. Ruby on your machine is optional.

```bash
docker compose run --rm dev bash
bundle install
bundle exec rake demo
```

`rake demo` creates the demo databases and claims the Redis and PostgreSQL containers for JobGuard. The containers keep their data in memory, so run it again after they restart.

## Checks

```bash
bundle exec rake                   # lint and unit tests, no services needed
bundle exec rake spec:integration  # real workers on all three backends, about 10 minutes
bundle exec rake spec:acceptance   # builds the gem and installs it in a clean app
bundle exec rake coverage
bundle exec rake benchmark RUNS=30
```

Only run one real-worker suite at a time. They share the demo databases.

## Pull requests

- Open an issue first for anything larger than a small fix, so nobody works on something that will not be merged.
- Keep one topic per pull request.
- Add a test that fails without your change. If a change claims something about a real worker, the test needs a real worker.
- Changes to preflight, cleanup or signals need a test showing that the unsafe case is refused.
- Do not make a timing problem go away with a retry or a sleep. Find the event to wait for.
- Update the docs and the changelog if users will notice.
- Say so in the pull request if you used AI tools, and make sure you can explain every line. See [AI_USAGE.md](AI_USAGE.md).

Code follows [.rubocop.yml](.rubocop.yml). The project prefers clear names over code comments.

## Reviews and releases

There is one maintainer at the moment, who reviews and releases. People who contribute regularly can be invited as reviewers. Release rights stay with accounts that use multi-factor authentication.

New backends are discussed in an issue before any code. They need someone who uses them and a public API to build on. See the [adapter guide](docs/adapter-authoring.md).

By contributing you agree that your work is released under the [MIT license](LICENSE.txt), and to follow the [code of conduct](CODE_OF_CONDUCT.md).
