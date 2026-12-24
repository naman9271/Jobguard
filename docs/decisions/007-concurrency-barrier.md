# ADR-007: Concurrency barrier

**Decision.** `concurrent_replay` starts two worker processes with one thread each. Both attempts must reach the same checkpoint before either continues. Overlap is proven only if both arrived before either attempt ended.

**Why.** Two processes also catch code that relies on an in-process mutex. Sleeping and hoping for overlap would make the result depend on the machine.

**Consequences.** Waiting is limited to a third of the scenario timeout, at most 10 seconds. If the attempts do not meet, both continue and the result is `inconclusive`. A checkpoint inside a lock can therefore never pass.
