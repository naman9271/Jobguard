# Changelog

This project follows [semantic versioning](https://semver.org). Until 1.0, minor releases may change the API.

## 0.1.0.beta1 - 2026-12-25

First beta. Try it and report what goes wrong.

- Adapters for Sidekiq, Solid Queue and GoodJob (experimental) that use the real queue and separate worker processes
- Scenarios: baseline, duplicate replay, retry after failure, retry exhaustion, concurrent replay, transaction commit and rollback, worker interruption, hard kill, dependency failure, workflows of several jobs, and combinations of faults
- Faults at the start and end of a job and around its transactions and HTTP requests, without changing the job
- Checks for idempotency that separate attempts, requests and accepted effects
- Scenario packs in YAML, nine of them included, and `chaos` for generated combinations of faults
- `diff` and `drift` to find regressions, `bundle` and `replay` to run a failure again, `matrix` and `migrate assess` to compare queues
- `timeline`, `graph`, `impact` and `retries` to explain a report, `passport` and `badge` to share one
- RSpec and Minitest integration, and a command line tool with `doctor`, `claim`, `capabilities`, `run`, `compare`, `cleanup` and `init`
- Text, JSON, JUnit and HTML reports
- Ownership markers, host allowlist and opt-in checks before anything is written

Known limitations:

- Tested on Linux only, on x86-64 and arm64. Windows is refused, and `jobguard cleanup` does not find leftover workers on macOS.
- Databases must be PostgreSQL or SQLite. MySQL is refused.
- Rows created by fixtures and jobs are not cleaned up.
- A run stops with an error after about 4 MB of recorded events.
- GoodJob needs 30 seconds or more to recover a killed job.
