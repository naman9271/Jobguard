# Writing an adapter

An adapter teaches JobGuard about one queue backend. It should use the backend's documented interfaces and must not write to its internal tables or keys, apart from deleting the run's own queue.

## The interface

Inherit from `JobGuard::Adapters::Base` and implement:

| Method | Returns or does |
|---|---|
| `name` | The adapter name. |
| `capabilities` | A `JobGuard::Capabilities` with the installed version and an answer for each scenario. |
| `verify_installed!` | Loads the gem and checks the version. Raises `PreflightError`. |
| `verify_backend_mode!(target)` | Refuses fake, inline or in-process modes. |
| `verify_target!(target)` | Raises `UnsupportedError` for jobs it cannot run. |
| `stores` | Stores to verify, besides the PostgreSQL databases Active Record knows. |
| `queue_store` | A short label such as `"redis"`. |
| `worker_settings(session)` | A hash that is handed to the worker as JSON. |
| `run_worker(runtime, settings)` | Runs in the worker process: boots the app, calls `verify_worker!(runtime, settings)` before it touches a queue, then `runtime.ready!`, and processes jobs until told to stop. |
| `observe(handle, session)` | An `Observation` with one of the states below. |
| `cleanup!(session)` | Removes everything in `session.queue_name` and the deliveries in `session.deliveries`, and nothing else. |
| `queue_record` | Optional. The Active Record class of the queue, so that jobs enqueued in a transaction that rolls back are not counted. |
| `recover!(handle, session)` | Optional. Runs the backend's manual recovery and returns a label for the report. |

States are `:pending`, `:scheduled`, `:retrying`, `:running`, `:finished`, `:failed` and `:absent`. Return `:absent` when the backend has no record. Do not guess.

Also set `ADAPTER_CLASSES` to the names of the Active Job adapter classes that belong to the backend, and make sure Active Job's `provider_job_id` is set after an enqueue. Without it JobGuard takes an enqueue as refused.

Active Job attempts are recorded for you. For native job classes, wrap execution in `runtime.track(delivery_id:, job_class:, execution:) { ... }`.

## Registration

```ruby
JobGuard::Adapters.register(:my_queue, library: "my_queue/jobguard_adapter") { MyQueue::JobGuardAdapter }
```

`library` is required inside the worker process, so the adapter is known there too.

`spec/support/file_queue_adapter.rb` in this repository contains a complete small adapter, used by the unit tests.

## Contract tests

```ruby
require "jobguard/adapter_contract"

RSpec.describe "my adapter", :jobguard do
  let(:adapter_name) { :my_queue }
  let(:job) { [SomeIdempotentJob, [1]] }

  include_examples "a JobGuard adapter"
end
```

## Review checklist

- [ ] The contract suite passes against the real backend.
- [ ] The demo's safe scenarios pass and its unsafe scenarios fail.
- [ ] Capabilities describe what was tested, including the versions.
- [ ] Unsupported scenarios are rejected with a reason.
- [ ] Two runs at the same time do not see each other's jobs.
- [ ] Unrelated jobs are neither run nor removed, also when the application configures more queues.
- [ ] Jobs enqueued by the job are followed in the `workflow` scenario and removed afterwards.
- [ ] A worker pointed at an unclaimed store refuses to start.
- [ ] No processes are left after stop, timeout and boot failure.
- [ ] Endpoints are covered by `stores` and never appear in errors.
- [ ] Differences after an interruption are documented, not smoothed over.
