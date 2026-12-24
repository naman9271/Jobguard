# ADR-005: Adapter API

**Decision.** Adapters implement a small set of methods and return value objects. Capabilities are declared per scenario for the installed version. There is no generic `retry!`; an optional `recover!` returns a label that ends up in the report.

**Why.** Retrying means something different in Active Job, in Sidekiq and as a manual step. One method for all three would hide what the tool is supposed to show.

**Backend access.** Adapters read state through `Sidekiq::Queue`, `Sidekiq::RetrySet`, `SolidQueue::Job`, `GoodJob::Job` and similar public classes. The only writes are enqueueing through Active Job, documented recovery methods, and deleting jobs in the run's own queue.

**Changes from the sketch in the specification.** `start_worker!`, `wait_ready!`, `enqueue!` and `stop_worker!` have default implementations, since they were the same for all backends. Worker boot moved into `run_worker`, which runs inside the worker process.
