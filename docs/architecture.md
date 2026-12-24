# Architecture

JobGuard has two sides that live in different processes: the runner, which is your test process or the CLI, and one or more workers, which are ordinary Sidekiq, Solid Queue or GoodJob processes started by the runner.

```mermaid
flowchart TD
  A[RSpec, Minitest or CLI] --> B[ScenarioBuilder]
  B --> C[Runner]
  C --> D[Preflight]
  C --> E[Session]
  E --> F[Adapter]
  E --> G[WorkerSupervisor]
  F --> H[(Redis or PostgreSQL)]
  G --> I[Worker process]
  H --> I
  I --> J[Event journal]
  E --> J
  C --> K[Probes]
  C --> L[Result and reporters]
```

## One run, step by step

1. The runner checks the environment, the opt-in marker, every endpoint and the ownership markers. Nothing is written before this passes.
2. It creates a run directory with a manifest, an empty event journal and the fault plan, and registers a queue name that only this run uses.
3. It starts the workers, each in its own process group, and waits until they report ready.
4. The scenario enqueues the job through the application's own queue adapter and watches the journal and the backend's public API until the job reaches a final state.
5. Your probes run in the runner process and are compared with the expected values.
6. Workers are stopped, the run's queue is emptied and the run directory is removed. This happens even if the runner raises or is interrupted.
7. The result is classified and written atomically.

## The parts

| File | What it does |
|---|---|
| `configuration.rb` | Validates and freezes settings. It cannot be told to skip safety checks. |
| `scenario_builder.rb` | The public DSL. Rejects incomplete or contradictory definitions early. |
| `runner.rb` | Owns the lifecycle, error categories, cleanup and final classification. |
| `session.rb` | The operations scenarios use: deliver, settle, wait, restart a worker. |
| `settlement.rb` | Combines the journal and the backend state into one job outcome. |
| `scenarios/` | One small class per scenario, listing the evidence it needs. |
| `adapters/` | Everything that knows about a specific backend. |
| `infrastructure/worker_supervisor.rb` | Starts and stops workers, and refuses to signal anything else. |
| `infrastructure/event_journal.rb` | The shared record of what happened. |
| `faults/` | The fault plan and the checkpoint behaviour inside workers. |
| `worker/` | The entry point and instrumentation loaded into the worker process. |

## Event journal

The journal is an append-only file of JSON lines in the run directory. Appends take an exclusive file lock, so the order of lines is the order of events across processes. It sits outside your database on purpose: an event stays recorded when a transaction rolls back, and data already written survives `kill -9`. [ADR-003](decisions/003-journal-transport.md) has the reasoning.

A journal may grow to 4 MB, which is thousands of events. After that nothing more is recorded and the run ends as `infrastructure_error`, because a result with missing events could not be trusted.

Timestamps in the journal are UTC and only used for reports. Ordering decisions use the line order, and deadlines use the runner's monotonic clock.

## Identifiers

| ID | Identifies | Where it appears |
|---|---|---|
| Run ID | One scenario run, and with it the one logical job under test | Queue name, run directory, report, worker environment |
| Delivery ID | One enqueue. Retries keep it. `duplicate_replay` and `concurrent_replay` have two. | Journal. Reports number the deliveries 1, 2, … |
| Attempt ID | One execution of `perform` in one process | Journal. Reports number the attempts. |

All deliveries of a run use the same arguments. If you pass them as a block, it is evaluated once.

## How attempts are observed

For Active Job, an `around_perform` callback on `ActiveJob::Base` records the start and end of each attempt, and Active Job's own notifications record retries and discards. For native Sidekiq jobs, a server middleware does the same. JobGuard never adds arguments to your job.

If a worker process dies, the end of the attempt is simply missing. The runner treats that as unknown until the backend says something definite.

## Settling

A delivery is settled when the journal and the backend agree on a final state:

| Outcome | Meaning |
|---|---|
| `completed` | The last attempt finished and no retry is waiting. |
| `failed` | The backend marked the job failed or dead, or retries ran out. An error that the job handled with its own `rescue_from` counts as `completed`. |
| `discarded` | Active Job discarded it. |
| `lost` | The attempt was cut off and the backend no longer knows the job, although a worker was available. |
| `not_enqueued` | A rolled back enqueue stayed away for the whole observation window. |
| `missing` | The backend has no trace of the job and no attempt was seen. |
| `unresolved` | The deadline passed first. |

The job outcome and the scenario status are separate fields. A scenario can pass while the job outcome is `lost`, if that is what you asked it to observe.

## Status rules

They are applied in this order:

1. Any setup, probe, report or cleanup error gives `infrastructure_error`.
2. A capability or policy that is not there gives `unsupported`.
3. Missing evidence or a timeout gives `inconclusive`.
4. A violated expectation gives `failed`.
5. Otherwise the result is `passed`.

A failed cleanup therefore always wins over a passing assertion.
