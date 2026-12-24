# Changelog

This project follows [semantic versioning](https://semver.org). Until 1.0, minor releases may change the API.

## 0.1.0 (not released yet)

First version.

- Adapters for Sidekiq, Solid Queue and GoodJob (experimental) that use the real queue and separate worker processes
- Scenarios: baseline, duplicate replay, retry after failure, retry exhaustion, concurrent replay, transaction commit and rollback, worker interruption, hard kill, and dependency failure
- RSpec and Minitest integration, and a command line tool with `doctor`, `claim`, `capabilities`, `run`, `compare`, `cleanup` and `init`
- Text, JSON, JUnit and HTML reports
- Ownership markers, host allowlist and opt-in checks before anything is written

Known limitations:

- Tested on Linux only. Windows is refused.
- Database ownership can only be verified on PostgreSQL.
- Rows created by fixtures and jobs are not cleaned up.
- A run stops with an error after about 4 MB of recorded events.
- GoodJob needs 30 seconds or more to recover a killed job.
