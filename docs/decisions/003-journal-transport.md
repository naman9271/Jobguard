# ADR-003: Event journal

**Decision.** Runner and workers share an append-only JSON lines file in the run directory. Each append takes an exclusive `flock`. One-shot faults and barrier arrivals are claimed by creating a file with `O_EXCL`.

**Alternatives.** The specification suggested a SQL journal. That needs a table in the application's database, a second connection so events survive rollbacks, and a different setup per database.

**Why.** The runner always starts its workers on the same machine, so a file is enough. It needs no schema and no dependency, is independent of the application's transactions, gives one order for all processes, and keeps what was written when a process is killed. A line cut off by a dying process is detected and skipped.

**Consequences.** Runner and workers must share a local filesystem. Network filesystems with unreliable locks are not supported. Workers on another machine would need another transport.

**Instrumentation.** Attempts are recorded through `around_perform`, Active Job notifications and Sidekiq middleware, all public. Checkpoints are explicit calls. Nothing is patched into application code.
