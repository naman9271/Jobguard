# ADR-009: Result schema and precedence

**Decision.** Results follow `schemas/result-v1.json`; `jobguard run` wraps them in `schemas/report-v1.json`. Status is decided in the order infrastructure error, unsupported, inconclusive, failed, passed. Exit codes combine as 2, 3, 1, 0.

**Why.** A broken experiment says nothing about the job, so it must not look like a pass or a failure. Missing evidence comes before failure because a violated count after a timeout may only mean the work was not finished.

**Compatibility.** Within version 1, fields are only added inside `facts`, `configuration` and `timeline`. Removing or changing anything else needs a new schema version. Optional top-level sections that older readers can ignore, such as `definition`, `fingerprint`, `lineage` and `workflow`, are also allowed. During 0.x this can happen in a minor release and is listed in the changelog.
