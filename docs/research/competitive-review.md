# Existing tools (JG-02)

Checked on 24 December 2026 by searching RubyGems, GitHub and Ruby Toolbox for real-worker testing, job idempotency, fault injection and adapter compatibility, and by reading the README of each close match. Download counts are totals from RubyGems and say little about active use.

| Tool | What it does | What it leaves open |
|---|---|---|
| [idempotency_check](https://github.com/AFornio/idempotency_check) 0.2.0 (November 2026, about 2,000 downloads) | Runs a block three times in process and compares database rows, mails and enqueued jobs. RSpec and Minitest matchers. Finds effects without hand-written probes. | Its README lists automatic retries and real concurrency as not covered. It needs the test, fake or inline adapters, so no real queue is involved. |
| [rspec-sidekiq](https://github.com/wspurgin/rspec-sidekiq) 5.3.0 (about 62 million downloads) | Matchers for Sidekiq jobs and options. | Checks enqueueing and configuration, not a separate worker. |
| Active Job test helpers | `assert_enqueued_jobs`, `perform_enqueued_jobs`. | In-process, on the test adapter. |
| [Sidekiq testing modes](https://github.com/sidekiq/sidekiq/wiki/Testing) | Fake, inline and disabled modes. | Disabled mode reaches Redis, but starting a worker, waiting for it and cleaning up is left to you. |
| [rogue_machines](https://github.com/seuros/rogue_machines) 0.5.0 | Arms named faults around calls in a running app. Ruby 4.0 and a native extension. | Knows nothing about queues, workers or outcomes. |
| [nonnative](https://github.com/alexfalkowski/nonnative) 4.0.1 | Starts processes and proxies for end-to-end tests of services in other languages, with fault injection. | General process harness, no job semantics. |
| [chaos-rb](https://github.com/BookingSync/chaos-rb) 0.1.0 (2020) | Injects CPU, memory and exception faults into methods. | Aimed at running apps, not repeatable tests. No release since 2020. |
| [Job Iteration](https://github.com/Shopify/job-iteration) 1.20.0 (about 12 million downloads) | Makes long jobs interruptible and resumable. | Solves the problem inside the job. It does not test whether a given job resumes correctly, so the two fit together. |
| [Mission Control Jobs](https://github.com/rails/mission_control-jobs) 1.3.1 (about 8.6 million downloads) | Dashboard to inspect, retry and discard jobs in running apps. | An operations tool, not a test tool. |
| [GitLab's idempotent worker examples](https://docs.gitlab.com/development/sidekiq/idempotent_jobs/) | A shared RSpec example that runs a worker twice in process. | Part of GitLab's own code. No real queue, retry or crash. |

Ruby Toolbox was searched for "job idempotency", "sidekiq testing", "fault injection" and "background job testing". Its results were checked by name and description, and only close matches were read further.

No result combined a real external worker, controlled failures and application-level assertions. That is a statement about this search, not proof that nothing exists.

## Overlap and what to do about it

`idempotency_check` is the closest. For jobs that only need "run it again and nothing changes", it is simpler than JobGuard and needs no services. JobGuard is worth its setup when the question involves a retry in the middle of a job, two workers at once, a transaction, or a worker that dies. The README points people to the simpler tool.

The commands around saved reports overlap less. Regression reports, replay files and signed records exist for test suites in general, but none of the tools above has them for job behaviour. Where a mature format or tool exists, JobGuard uses it instead of its own: JUnit for CI, Graphviz for graphs, Ed25519 or RSA through OpenSSL for signatures.

## Upstream first

[Solid Queue #711](https://github.com/rails/solid_queue/issues/711) asked for support for using Solid Queue in tests. It is closed. The maintainers pointed to Active Job's test adapter, and the reporter answered that this does not let them test `limits_concurrency`. So the need was reported at least once, and upstream does not plan to cover it in the gem. A documentation contribution there may still be welcome and should be discussed with the maintainers first.

## Name

On 24 December 2026 `jobguard`, `job_guard` and `job-guard` were all free on RubyGems. Several unrelated GitHub repositories use the name JobGuard, mostly for detecting job scams. A trademark search has not been done.

## Not done

Interviews with developers (JG-01) and pilot users need real people and have not happened. Nothing in this repository should be read as evidence of demand.
