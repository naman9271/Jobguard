# JobGuard

Test what your Ruby background jobs do when things go wrong: a duplicate delivery, a crash halfway, two workers at once, a rolled back transaction, a killed process.

Most job tests call `perform` directly or use a fake queue. JobGuard puts the job through your real queue and a separate worker process, causes one specific failure, and then checks what you care about, such as "the customer was charged once".

```ruby
result = JobGuard.scenario(:retry_after_failure)
                 .job(PaymentJob, order.id)
                 .fault(:raise_once, checkpoint: :after_charge)
                 .expect("accepted charges", equals: 1) { Charge.where(order: order).count }
                 .run

expect(result).to be_reliable
```

If the job creates a new idempotency key on every attempt, you get this:

```text
JobGuard 0.1.0.beta1 | sidekiq 8.1.8 oss | real_worker
Scenario: retry_after_failure / UnsafePaymentJob
Name: retry after the charge keeps one charge
Run: 20261224005916-01d08bb99f (6124 ms)
  Deliveries: 1, attempts observed: 2, job outcome: completed
  Retry mechanism: active_job
  FAIL accepted charges: expected 1, observed 2
  ok   order is paid: expected true, observed true
  Cleanup: complete
FAIL: an expectation was violated
Report: tmp/jobguard/20261224005916-01d08bb99f.json

1 scenario(s): 1 failed
```

**Status:** 0.1.0.beta1, experimental. The API can change.

## What it can test

| Scenario | Question |
|---|---|
| `baseline` | Does the job work at all with the real queue? |
| `duplicate_replay` | What if the same job is enqueued twice? |
| `retry_after_failure` | What if it crashes halfway and is retried? |
| `retry_exhaustion` | What is left behind when retries run out? |
| `concurrent_replay` | What if two workers run it at the same moment? |
| `transaction_commit`, `transaction_rollback` | Can the job run before, or without, the commit? |
| `worker_interrupt` | What if a deploy stops the worker mid-job? |
| `hard_kill` | What if the worker process dies? |
| `dependency_failure` | What if an API times out, or accepts a request and drops the connection? |
| `workflow` | Do all the jobs that this job starts run, once and in order? |
| `fault_injection` | What if several of these happen together? |

And with the reports you can:

| Command | Use |
|---|---|
| `drift`, `diff` | Fail the build when a job became less reliable than before |
| `replay` | Run a recorded failure again, on the same or another backend |
| `matrix`, `migrate assess` | See what each queue does with the same job |
| `chaos` | Try generated combinations of faults, from a seed |
| `timeline`, `graph`, `impact`, `retries` | Find out what happened, what depends on what, and which retry rules apply |
| `run --pack payments` | Use a ready set of scenarios for a common kind of job |
| `passport`, `badge` | Hand over the evidence |

It works with **Sidekiq**, **Solid Queue** and **GoodJob** (experimental), from RSpec, Minitest or the command line, and reports as text, JSON, JUnit or HTML. Exact versions are in [adapter support](docs/adapter-support.md).

A scenario only passes when JobGuard saw the evidence: the job ran in another process, the fault fired, the retry was real. If it could not tell, the result is `inconclusive`, not a pass.

## Try it

You need Docker.

```bash
docker compose run --rm dev bash
cd examples/rails_demo && bin/setup
export RAILS_ENV=test JOBGUARD_ENABLED=1
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/safe_scenarios.rb
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/unsafe_scenarios.rb
```

The first file passes. The second has the same expectations for badly written jobs, and fails. The [quickstart](docs/quickstart.md) continues from here and shows how to add JobGuard to your own app.

## Safety

JobGuard starts and kills processes and clears its own queues, so it refuses to run unless the environment is `test`, `JOBGUARD_ENABLED=1` is set, every host is on your list, and every Redis and database has been claimed as disposable while it was empty. There is no option to skip this. Read the [safety guide](docs/safety.md) before adding it to an app.

## When not to use it

- If you only need "run it twice and nothing changes", [idempotency_check](https://github.com/AFornio/idempotency_check) is simpler and needs no services.
- If you want to check that a job was enqueued, use Active Job's test helpers or [rspec-sidekiq](https://github.com/wspurgin/rspec-sidekiq).
- It is not for production, staging or load tests.
- A passing scenario shows what happened in that run with that configuration. It does not prove exactly-once delivery.

Each scenario starts a real worker, which takes a few seconds. Use it for the handful of jobs where a mistake is expensive.

## Documentation

- [Quickstart](docs/quickstart.md)
- [Scenario catalogue](docs/scenario-catalogue.md)
- [Scenario packs](docs/scenario-packs.md)
- [Working with saved reports](docs/saved-reports.md)
- [Recipes](docs/recipes.md) for payments, emails, webhooks, imports and transactions
- [Configuration](docs/configuration.md)
- [Safety guide](docs/safety.md)
- [Adapter support](docs/adapter-support.md)
- [Running in CI](docs/ci.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Comparing or changing queues](docs/migration.md)
- [Architecture](docs/architecture.md) and [decisions](docs/decisions/README.md)
- [Writing an adapter](docs/adapter-authoring.md)

Questions and bug reports go to the [issue tracker](https://github.com/naman9271/Jobguard/issues), security problems through [SECURITY.md](SECURITY.md). See [CONTRIBUTING.md](CONTRIBUTING.md) to help.

[MIT license](LICENSE.txt).
