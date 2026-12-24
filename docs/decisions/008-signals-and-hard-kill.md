# ADR-008: Signals and hard kills

**Decision.** `worker_interrupt` and `hard_kill` ship, behind `allow_destructive_faults`. A signal is only sent to a process whose group was created by the same run. Linux is the reference platform.

**Findings from the feasibility spike (JG-25).** With one job held at a checkpoint and the process running it killed:

| Backend | Observed |
|---|---|
| Sidekiq OSS 8.1.8 | The job was gone from the queue and every set. A new worker never got it. |
| Solid Queue 1.7.2 | The supervisor replaced the worker and marked the job failed. |
| GoodJob 4.24.3 | The job stayed locked until GoodJob noticed the dead process, then ran again. |

All three match the documentation of the projects, and the results repeat. That is stable enough to ship as an observation.

**Consequences.** The default expected outcome of `hard_kill` is `any`, and every report carries a note about its limits. `lost` is only reported when a worker was available to pick the job up. macOS should work but is not tested. Windows is refused.
