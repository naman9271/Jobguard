# ADR-004: Isolation

**Decision.** The user provides disposable services and claims them once. Each run then uses its own queue name, run directory and worker processes inside them.

**Alternatives.** Starting a Redis and PostgreSQL per run gives stronger isolation but makes Docker a runtime dependency and adds seconds to each scenario.

**Why.** A marker inside the service proves ownership in a way a host or database name cannot. Claiming only empty stores means a mistake is refused instead of destructive.

**Consequences.** Runs can overlap safely, which the integration suite checks. Sidekiq's scheduled, retry and dead sets are shared between runs, so cleanup filters by queue. Application tables are shared too, so fixtures should use their own records. Only PostgreSQL databases can be verified for now, because the marker is a database comment.
