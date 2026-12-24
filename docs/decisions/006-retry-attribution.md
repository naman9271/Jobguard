# ADR-006: Telling retries apart

**Decision.** A retry is another attempt with the same delivery ID: the Active Job ID, or the JID for native Sidekiq jobs. Its mechanism is `active_job` when Active Job announced it with `enqueue_retry`, otherwise the backend's name. A second enqueue is a new delivery, never a retry.

**Why.** Active Job keeps its job ID across retries on every backend, while backend IDs change. Relying on backend IDs would count some retries as new jobs.

**Consequences.** `duplicate_replay` can never be presented as native redelivery. A manual recovery is recorded as its own event and named in the report. If no retry appears and the job ended, the scenario is `unsupported`; if time ran out, it is `inconclusive`.
