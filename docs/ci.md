# Running in CI

A GitHub Actions job for a Rails app that uses Sidekiq:

```yaml
name: reliability
on: [push, pull_request]

permissions:
  contents: read

jobs:
  jobguard:
    runs-on: ubuntu-latest
    timeout-minutes: 15
    services:
      redis:
        image: redis:7-alpine
        ports: ["6379:6379"]
        options: --health-cmd "redis-cli ping" --health-interval 2s --health-retries 20
      postgres:
        image: postgres:17-alpine
        env:
          POSTGRES_PASSWORD: postgres
        ports: ["5432:5432"]
        options: --health-cmd pg_isready --health-interval 2s --health-retries 20
    env:
      RAILS_ENV: test
      JOBGUARD_ENABLED: "1"
      REDIS_URL: redis://localhost:6379/0
      DATABASE_URL: postgres://postgres:postgres@localhost:5432/app_test
    steps:
      - uses: actions/checkout@v7
      - uses: ruby/setup-ruby@v1
        with:
          bundler-cache: true
      - run: bin/rails db:create db:schema:load
      - run: bundle exec jobguard claim --adapter sidekiq --yes
      - run: >-
          bundle exec jobguard run --adapter sidekiq
          --file spec/jobguard/payment_scenarios.rb
          --format junit --output tmp/jobguard/junit.xml
      - uses: actions/upload-artifact@v7
        if: always()
        with:
          name: jobguard
          path: |
            tmp/jobguard/*.json
            tmp/jobguard/junit.xml
          retention-days: 7
```

## Notes

- Service containers are new for every job, so `claim --yes` is safe there. Do not use `--yes` against anything long-lived.
- Claim right after the schema is loaded, before seeds or fixtures add rows. `db:prepare` also loads seeds, so do not use it here.
- Use the `pull_request` trigger, not `pull_request_target`. Scenario files are code, and a fork's code must not run with your secrets.
- Do not give this job production secrets. It does not need any.
- Upload the reports, not the run directory or worker logs.
- Do not wrap the command in a retry. If a scenario is sometimes `inconclusive`, raise its timeout or fix the cause.

## Compare with the main branch

Keep a JSON report of the main branch, for example as an artifact, and fail only on what got worse:

```bash
bundle exec jobguard drift --adapter sidekiq --baseline baseline.json \
  --scenario spec/jobguard/payment_scenarios.rb --save current.json
```

See [saved reports](saved-reports.md#what-changed-since-last-time) for the exit codes.

## Reading the result

JUnit output maps `failed` to a failure, optional unsupported scenarios to skips, and everything else that did not pass to an error.

Exit code 1 means a job broke an expectation. Exit codes 2 and 3 mean the experiment could not answer the question, and should not be treated as success.
