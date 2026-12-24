# Comparing queues before a migration

`jobguard migrate assess` answers one question: what would change if this application moved from one queue to another?

```bash
bundle exec jobguard migrate assess spec/jobguard/payment_scenarios.rb --from sidekiq --to solid_queue
```

It runs the scenarios on both, and lists what breaks, what behaves differently, what the new backend does not support, what to look at in your configuration and what is still unproven. The exit code is 1 when a scenario fails on the new backend, and 3 when a scenario had no clear answer on one side or one of the seven basic scenarios was not run. It never touches queued jobs or your configuration.

`jobguard matrix` prints the same runs as a table for two or more backends, also as HTML. The `migration` [pack](scenario-packs.md) has a set of scenarios for the points where backends differ most.

## The short comparison

`jobguard compare` runs the same scenarios once per backend, each in a freshly started application, and lists what differed.

```bash
bundle exec jobguard compare --adapters sidekiq,solid_queue \
  --file spec/jobguard/payment_scenarios.rb
```

The application needs both backends in its bundle and has to choose one from `JOBGUARD_ADAPTER`:

```ruby
config.active_job.queue_adapter = ENV.fetch("JOBGUARD_ADAPTER", "sidekiq").to_sym
```

Example output, shortened:

```text
killed import never duplicates rows
  sidekiq      passed
  solid_queue  passed
  differs in job outcome: sidekiq=lost, solid_queue=failed
```

Both runs passed, but the behaviour behind them is different. That line is the reason to run the comparison.

## What usually differs

| Topic | Sidekiq OSS | Solid Queue | GoodJob |
|---|---|---|---|
| Worker killed while running a job | The job can be lost | The job is marked failed and waits for someone to retry it | The job runs again after the dead process is noticed |
| Enqueue inside a transaction | Visible at once | Visible at once with a separate queue database, transactional with a shared one | Transactional when it shares the application database |
| An error no `retry_on` handles | Sidekiq retries it, 25 times by default | The job is failed at once | The job is discarded with its error |

The first two rows were observed in JobGuard's own suite with the versions in [adapter support](adapter-support.md). The last row also relies on each project's documented defaults. Your configuration may behave differently, so run your own.

## A practical order

1. Write scenarios for the jobs that touch money, messages or imports.
2. Get them passing on the current backend.
3. Run `migrate assess` with the new backend and read every difference.
4. Set `enqueue_after_transaction_commit = true` on jobs that depend on committed data, unless you are sure about the topology.
5. Add `retry_on` where you relied on Sidekiq's own retries.
6. Decide who retries failed jobs after a crash, and test that with `hard_kill` and `.recovery(:manual)`.

## What a comparison cannot tell you

- Whether the backends give the same guarantees. Equal results only mean equal results for these scenarios.
- Anything about throughput, latency or load.
- How to move jobs that are already queued. JobGuard does not translate or move jobs.
- Anything about paid extensions. Only Sidekiq OSS is covered.
