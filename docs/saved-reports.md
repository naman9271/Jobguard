# Working with saved reports

Every scenario writes a JSON file to `tmp/jobguard`. To get one file for a whole run, use `--format json`:

```bash
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/payment_scenarios.rb \
  --format json --output baseline.json
```

The commands on this page read such a file. Apart from `drift` and `replay` they start nothing and need no services. A report is checked when it is read: one that contradicts itself, for example a `passed` result with a violated expectation, is refused.

## What changed since last time

```bash
jobguard diff --baseline baseline.json --current current.json
bundle exec jobguard drift --adapter sidekiq --baseline baseline.json --scenario spec/jobguard/payment_scenarios.rb
```

`diff` compares two files. `drift` runs the scenarios first and then compares. A scenario is recognised by its name and backend, so renaming one looks like a removed and a new one.

| Change | Means | Exit code |
|---|---|---|
| regression | It passed or is new, and fails; more effects are duplicated, or a failure got worse | 1 |
| unverified | It was decided before and now is missing or inconclusive, or the scenario itself changed: another job, fault, expectation or outcome | 3, or 0 with `--allow-unverified` |
| warning | More attempts, another retry mechanism or job outcome, much slower | 0, or 1 with `--strict` |
| improvement | It failed and now passes | 0 |

A scenario that disappeared is never counted as fixed. Slower means more than twice the time by default, see `--max-slowdown`. One slow run on a busy machine is not proof of anything, which is why it is only a warning.

`--save next.json` keeps the new report as the next baseline.

## What happened, in order

```bash
jobguard timeline report.json --only "retry after"
```

This lists enqueues, attempts, checkpoints, faults, commits, requests, retries, probes and cleanup. The order is the order in which events were written to one locked file, not the clocks of the processes. When an attempt has a start and no end, the timeline says so. It keeps up to 200 steps for each scenario and says how many it left out.

`jobguard report report.json --format html --output report.html` turns a saved report into a page with the same timeline. It works offline and loads nothing from elsewhere.

## Run a failure again

```bash
jobguard bundle --report report.json --output failures
bundle exec jobguard replay failures/<name>.json
bundle exec jobguard replay failures/<name>.json --adapter solid_queue --times 5
```

`bundle` writes one file for each result that did not pass. `replay` runs that scenario again with the recorded limits and seed.

A bundle holds no code and no job arguments. It names a scenario file in `spec/jobguard` or `test/jobguard`, or a pack binding in `packs/` below it, and `replay` loads that file only when it still has the recorded checksum. After you changed it, for example to fix the job's fixture, pass it with `--file`.

| Outcome | Exit code |
|---|---|
| `reproduced`, `different_failure` | 1 |
| `not_reproduced` | 0 |
| `blocked`: it could not run here | 2 |
| `inconclusive`, `changed_definition` | 3 |

The report also says `same configuration` or `approximate`, and what is different. Even with the same configuration the operating system decides when processes run, so a failure that depends on timing may need `--times`. A case that `chaos` generated has no scenario file. Repeat it with `jobguard chaos --case ID`.

## What depends on what

```bash
jobguard graph --report report.json --format dot --output jobs.dot
jobguard impact --report report.json --dependency payment-provider
```

The graph shows jobs, the jobs they enqueued, queues, dependencies and shared resources. Each connection is marked `observed` when a run showed it, or `declared` when it only comes from a scenario, such as `uses:` on a workflow step. `impact` lists what is affected directly and through other jobs, and what the report shows went missing or was repeated.

Only jobs that ran in a scenario are known. A job enqueued on a path no scenario takes is not in the graph.

## Retry policies

```bash
bundle exec jobguard retries --adapter sidekiq --job PaymentJob --report report.json
```

Shows `retry_on`, `discard_on` and the backend's own retries as declared, and next to it what a report observed. It points out jobs that never retry, retries without an end, and `retry_on` combined with Sidekiq's own retries, which multiply. `retry_on` blocks and other decisions made at run time cannot be read from the class, and are reported as unknown.

## Passports and badges

A passport is a report in a sealed file that you can hand to someone else.

```bash
openssl genpkey -algorithm ed25519 -out passport-key.pem
openssl pkey -in passport-key.pem -pubout -out passport-key.pub
jobguard passport create --report report.json --sign-key passport-key.pem --output passport.json
jobguard passport verify passport.json --public-key passport-key.pub
```

`verify` checks the digest, the signature, the format, that the results agree with each other, that all of them were conclusive, and that they are at most 30 days old (`--max-age`). It exits with 1 when a check fails and with 3 when evidence is missing or a signature was not checked. Without a signature the digest only shows accidental changes, because anyone can compute a new one.

```bash
jobguard badge --report report.json --output jobguard.svg
```

The badge says how many scenarios passed, on which backend versions and on which day. There is no score.

A passport or badge says what happened in those runs. It does not show that the application is reliable in general.
