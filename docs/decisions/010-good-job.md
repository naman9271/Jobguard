# ADR-010: GoodJob support

**Decision.** The GoodJob adapter ships in 0.1 as experimental.

**Context.** The specification makes this adapter depend on a confirmed user need. That need has **not** been confirmed. It was built anyway because the project owner asked for the full scope at once.

**Why keep it.** It passes the same contract, scenario and safety suites as the other two. It is also the only backend here that shares the application database and recovers killed jobs by itself, which showed that the scenarios do not assume one kind of queue.

**Revisit when.** Nobody uses it by 1.0, or it starts to slow down work on the other adapters.
