# Engineering report for 0.1.0.beta1

This maps the project requirements to what exists, how it was checked, and what is still open. It describes the state on 25 December 2026.

**In short:** every code requirement except FR-24 is implemented and tested against real workers. No version has been released, no person outside the project has tried it, and the code has not had an independent code review. It is not ready for a 1.0 decision, and those three points should be closed before 0.1.0.

## What was run

The table shows local runs, in containers, on one Linux machine. The same code, apart from the version number and the check that packs make of it, passed [CI on GitHub](https://github.com/naman9271/Jobguard/actions/runs/51662851433) with the unit, integration and gem tests on all three tuples and on Linux arm64, plus five benchmark rounds per backend on each. One safety test is skipped there because it needs services on a second host name.

| Check | Result |
|---|---|
| Unit tests, Ruby 3.3.14, 3.4.13 and 4.0.10 | 404 examples, 0 failures on each |
| Coverage of the core by unit tests | 97.2% lines, 90.6% branches. Code that needs a live backend is left out of this number. |
| Coverage of the whole library by unit and integration tests, real workers included | 98.9% lines, 92.5% branches. CI measures it on the reference tuple and requires 95% and 90%. |
| Integration suite, reference tuple | 83 examples, 0 failures |
| Integration suite, oldest tuple | 83 examples, 0 failures |
| Integration suite, Ruby 4.0 tuple | 83 examples, 0 failures |
| Built gem installed in a clean copy of the demo, on each tuple | 7 examples, 0 failures |
| Planted mistakes in the code that decides on drift, replay, passports, settlement, workflows and repetition | Most were caught. Those that were not change wording or make no difference to a result; the others led to new tests. |
| Known vulnerabilities in dependencies, Brakeman on the demo | None found |
| Quickstart followed in a new Rails app | Broken job failed and fixed job passed, for a duplicate and for a retry |
| 30 rounds of the core scenarios per backend | 450 results, none unexpected. See [benchmark](benchmark.md). |
| Demo in a container network without internet access | Careful jobs 10 of 10 passed on Sidekiq and on Solid Queue, broken jobs 5 of 5 failed on Sidekiq |
| Eight rounds of every safe and unsafe demo scenario per backend | 408 results, none unexpected |
| A payment job in a new Rails app with the built gem, on all three backends | A mocked test passed the broken job. JobGuard failed it, replayed the failure, passed the corrected job, and `drift` caught the bug when it came back. |
| RuboCop | No offenses |

## Problems found while testing

These were found by the project's own suites, by CI or by reading the code against the specification, and fixed. They are listed because they show where the risk is.

| Problem | Fix |
|---|---|
| **A false pass.** Job arguments given as a block were evaluated again for each delivery. If the block created a record, `duplicate_replay` sent two different inputs, and a job that duplicates its work passed. | The block is evaluated once per run, with a regression test |
| A worker that exited between two checks was reported as stopped without its exit status. The first CI run on GitHub showed it; no local run had. | A worker counts as running until its exit status is known |
| **A lost failure.** `exit` in a probe or a definition ended `jobguard run` with exit code 0 and no report, even after another scenario had failed. Unusual exceptions used code 1. | Both become an `infrastructure_error` result, and the others are kept |
| **False passes.** `dependency_failure` with a plan that contains no failure, or whose only failure the job swallowed; `retry_exhaustion` for a job that never retries; `retry_after_failure` when the fault hit the last attempt; an `error:` class the worker could not load; `transaction_rollback` on Sidekiq when a callback had moved the job to another queue. | Refused, `unsupported` or `inconclusive`, each with a regression test |
| **A false failure.** `transaction_commit` blamed the job when the runner was slow to notice its own commit. GoodJob reported `discard_on` as a failure. | The early start is recorded before the commit, and a discard is recognised on every backend |
| **A safety gap.** Preflight did not see replicas and databases with `database_tasks: false`, and nothing stopped a worker whose own settings pointed at another Redis or database. | Preflight reads every configuration, and the worker checks hosts and ownership itself before it takes a job |
| A native Sidekiq job with `retry_queue` was reported as having no retry and left an entry in the retry set | The retry stays on the queue of the run, and cleanup also matches job IDs |
| An enqueue that never returned hung the run, and one broken definition discarded the whole report | The enqueue has a deadline, and a broken definition becomes an `infrastructure_error` result |
| Nothing limited the size of the event journal | It stops at 4 MB and the run ends as `infrastructure_error` |
| Rails turns on the query cache around RSpec examples, so JobGuard kept reading old job states on Solid Queue and GoodJob | The cache is cleared before every observation and every probe |
| Solid Queue changes its process title, which hides its environment from `jobguard cleanup` | Workers also hold a file in the run directory open, and cleanup looks for that |
| **False passes in the idempotency check, before its first release.** Any accepted request counted as a repeat, also a lookup or a login, and any checkpoint counted as after the effect. A job that charges twice could be called `held`. | Lookups never count, the request or checkpoint has to be named, and otherwise the result is `inconclusive` |
| **False failures in the same check.** A `GET` before the charge was counted as a second charge, and four scenarios of the packs `webhooks` and `external_api` could not pass for a correct job. | Both fixed. The packs now run against real workers in the integration suite. |
| `diff` found nothing wrong when a scenario kept its name but lost its fault or tested another job | Any such change is `unverified`, exit code 3 |
| Sidekiq workers also took jobs from capsules the application had configured, and cleanup could remove child jobs of others | A worker reads the queue of its run only, and cleanup goes by job ID |
| A worker in another container could be taken for a dead one, because both had the same process number | The runner holds a file lock, and cleanup checks that |
| An error the job handled with `rescue_from` was reported as a failed job | It counts as `completed` |
| A Ruby error in a scenario file exited with 1, the code for a violated expectation | It exits with 2 |
| Sidekiq 7.3.9 with connection_pool 3 never runs scheduled retries. This is not a JobGuard bug, and JobGuard reported `inconclusive`. | Documented in [troubleshooting](troubleshooting.md), tested with 7.3.10 |

## Functional requirements

| ID | Status | Where it is checked |
|---|---|---|
| FR-01 Configuration and preflight | Done | `spec/unit/configuration_spec.rb`, `spec/integration/safety_spec.rb` |
| FR-02 Job target | Done | `spec/unit/builder_spec.rb` |
| FR-03 Baseline | Done | `spec/integration/backends_spec.rb` |
| FR-04 Duplicate replay | Done | same, safe and unsafe |
| FR-05 Transient failure and retry | Done | same, including the job without a retry |
| FR-06 Probes | Done | `spec/unit/builder_spec.rb`, `runner_spec.rb` |
| FR-07 Sidekiq | Done | integration suite, including native jobs |
| FR-08 Solid Queue | Done | integration suite, with a separate and a shared database |
| FR-09 Bounded execution | Done | `spec/unit/runner_spec.rb`, `infrastructure_spec.rb` |
| FR-10 RSpec | Done | demo `spec/reliability` |
| FR-11 Text and JSON | Done | `spec/unit/reporters_spec.rb`, schema checks on real reports |
| FR-12 CLI | Done | `spec/unit/cli_spec.rb` |
| FR-13 Demo | Done | acceptance suite |
| FR-14 Concurrent replay | Done | integration suite, overlap across two processes |
| FR-15 Transactions | Done | integration suite |
| FR-16 Graceful interruption | Done | integration suite |
| FR-17 Hard kill | Done | integration suite, outcome differs per backend |
| FR-18 Capabilities | Done | `spec/unit/runner_spec.rb`, contract suite |
| FR-19 GoodJob | Done, experimental | The demand it depends on is not confirmed, see [ADR-010](decisions/010-good-job.md) |
| FR-20 Minitest and JUnit | Done | demo `test/reliability`, `reporters_spec.rb` |
| FR-21 Comparison | Done | integration suite |
| FR-22 CI workflow | Done | [Green run](https://github.com/naman9271/Jobguard/actions/runs/51662851433), [CI guide](ci.md) |
| FR-23 HTTP failures | Done | `dependency_failure` scenarios |
| FR-24 More adapters | Not done | Needs demand first. An [adapter guide](adapter-authoring.md) exists. |
| FR-25 HTML report | Done | `reporters_spec.rb`, looked at in Chrome |

## Mandatory test cases (specification 13.2)

All twenty have an automated test. Those that depend on queue behaviour run against real backends. The case where cleanup itself fails is simulated with the file queue adapter from the unit tests, which also uses separate worker processes.

## Deliverables

| ID | Status |
|---|---|
| D01 Repository and gemspec | Gem builds. Files are in the public GitHub repository. No tag or release yet. |
| D02–D08 Core, adapters, scenarios, reports, demo | Done |
| D09 CI and matrix | Done, [three tuples and arm64 passed](https://github.com/naman9271/Jobguard/actions/runs/51662851433). The release workflow has not been used. |
| D10 Documentation | Written. **No independent onboarding trial.** |
| D11 Alpha release | **Not published** |
| D12–D16 Advanced scenarios, Minitest, comparison, GoodJob | Done |
| D17 Benchmark, support policy, migration | Done |
| D18 Contributor and security docs | Done. Private reporting still has to be switched on in GitHub. |
| D19 Pilot feedback | **Not done** |
| D20 Stable release | **Not done.** This report links files instead of issues and pull requests, because there are none. |

## Success targets (specification 4.3)

| Target | Status |
|---|---|
| Good and broken fixtures give the expected result | Met locally on all three backends |
| 30 runs in a row without unexplained results | Met for the core scenarios on one laptop. CI does 5 in a row. |
| No contamination between runs | None seen in the isolation tests |
| Nothing left running after normal runs, errors and killed runners | Met in the teardown tests |
| Duplicate replay under 10 seconds | Median 3.5 s on Sidekiq, 2.0 s on Solid Queue, 2.6 s on GoodJob. The longest took 7.4 s. |
| A new developer gets a first result in 15 minutes | **Not measured** |
| Five interviews, two trial users, three pilots | **Not done** |
| CI passes on the support matrix | Yes, [latest full run](https://github.com/naman9271/Jobguard/actions/runs/51662851433) |

## Release checklist (specification 15.4)

| Item | Status |
|---|---|
| Mandatory scenarios pass and fail as they should | Yes, locally |
| No unsupported capability is advertised | Yes |
| Safety and teardown tests pass | Yes, locally. No outside security review. |
| Report schema and exit codes are stable and tested | Yes, with a stored report for every status |
| Clean install of the built gem | Yes, locally |
| Compatibility table matches CI | Yes |
| Repeatability target | Yes, locally |
| Quickstart tested by someone else | **Open** |
| Maintainer can reproduce the release | **Open** |
| Artifact, tag and changelog linked | **Open**, nothing is released |

**Decision: ready for a beta once the code has had an independent review. Not ready for 0.1.0.**

## Backlog

| Items | Status |
|---|---|
| JG-01 Interviews | **Not done**, needs people. An [interview guide](research/interview-guide.md) is ready. |
| JG-02 Audit | Done, see [existing tools](research/competitive-review.md) |
| JG-03 Name, license, versions | Done except the trademark check |
| JG-04 Public RFC | Decisions are written down. **No public feedback was asked for.** |
| JG-05–18 Foundation, Sidekiq, Solid Queue, CLI | Done |
| JG-19 Quickstart | Written. The independent attempt is **not done**. |
| JG-20 Publish alpha | **Not done** |
| JG-21–28 Concurrency, transactions, interruption, redaction, matrix | Done |
| JG-29, JG-30 Pilots and beta | **Not done** |
| JG-31, JG-32 Minitest, comparison | Done |
| JG-33 GoodJob demand | **Not confirmed**, JG-34 was built anyway |
| JG-35 Docs and security process | Done |
| JG-36 Stable release review | **Deferred**, blocked by the open items above |

## Differences from the specification

- The event journal is a locked file instead of a SQL table ([ADR-003](decisions/003-journal-transport.md)).
- `require_owned_resources = false` is an error instead of a setting.
- `claim` and `cleanup` commands were added, because ownership needs a way to be recorded and killed runs leave files behind.
- The contract tests live with the demo in `examples/rails_demo/spec/contract`, since they need an application.
- JobGuard does not block outbound network access itself. The `offline` service in `compose.yml` does, and the demo passes in it.
- Several features go beyond the specification: workflows, combined faults, idempotency checks, `drift`, `replay`, `matrix`, `migrate assess`, `chaos`, scenario packs, `graph`, `impact`, `retries`, passports, badges and SQLite support. They are listed in the [changelog](../CHANGELOG.md) and do not count towards the tables above.
- The file made by `jobguard init` has no explanatory comments. The [configuration page](configuration.md) explains each setting.

## Known limitations

- Linux only so far, on x86-64 and arm64. On macOS three unit tests fail, because finding leftover processes needs `/proc`.
- Databases have to be PostgreSQL or SQLite. MySQL is refused.
- Whether an effect was repeated can only be judged with the help of your scenario, see [idempotency](scenario-catalogue.md#idempotency).
- Fixture rows are never removed by JobGuard.
- Masking in reports works on patterns and can miss a secret.
