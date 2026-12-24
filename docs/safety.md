# Safety guide

JobGuard starts and stops processes, enqueues jobs and deletes what it created. It is meant for disposable test services only.

## What has to be true before a run

| Check | How it works |
|---|---|
| Environment | `RAILS_ENV`, `RACK_ENV` and `Rails.env` must all say `test`. Unknown names are refused. |
| Opt-in | `JOBGUARD_ENABLED=1` must be set. |
| Hosts | Redis and every database in `database.yml` must be on a host listed in `allowed_hosts`. Exact names only. Replicas and databases with `database_tasks: false` count too. |
| Ownership | Redis and every PostgreSQL or SQLite database must carry a JobGuard marker for this project. |
| SQLite files | They must be inside the application directory, and not be the file of another environment. |
| Backend mode | Fake, inline, test and async queue adapters are refused. |
| Transactions | No database transaction may already be open around the scenario. |

Run `bundle exec jobguard doctor` to see each check.

The worker process checks hosts and ownership again before it takes a job, and refuses to start if it uses other stores than the test process, because `config.worker_env` or its own configuration can point it somewhere else.

There is no option to skip a check. Setting `require_owned_resources = false` is an error.

## Ownership markers

An allowed host is not enough. `localhost` can be a tunnel to production, and a database called `app_test` can hold real data. So each store has to be claimed once:

```bash
JOBGUARD_ENABLED=1 bundle exec jobguard claim --adapter sidekiq
```

This writes a key called `jobguard:owner` to Redis, a comment to each PostgreSQL database and a view called `jobguard_owner` to each SQLite file. It only works on empty stores: any key in Redis, or any row outside the Rails schema tables, stops it. If a claim is refused, recreate the service or database and claim it again. Recreating a database also removes its marker, so claim again after `db:drop` or `db:test:prepare`.

The marker contains the project name. A Redis claimed by one project cannot be used by another.

## What gets cleaned up

- Processes started by this run. They run in their own process group. They get `TERM` first and `KILL` only if they ignore it past the teardown limit.
- Jobs in the queue named after this run, including its scheduled, retry and dead entries in Sidekiq. Jobs that this run's jobs enqueued are removed by job ID.
- The run directory.

Ctrl-C stops the run and starts this cleanup. Pressing it again during cleanup has no effect, so that nothing is left behind.

JobGuard never runs `FLUSHALL`, truncates tables or clears a queue it did not name. **Your fixtures and the effects of your jobs are yours to clean up**, because only you know which rows belong to the test.

If the runner itself is killed with `kill -9`, the workers notice within about a second and shut down. `jobguard cleanup` then clears the queue and run directory left behind. It leaves a run alone while its runner is alive, also when the runner is in another container on the same machine. It only touches processes that can be tied to the run, by the run ID in their environment or by a file they hold open in the run directory.

## Jobs of others in the same store

A claimed store is empty at first, but your own tests may leave jobs in it. The worker only takes jobs from the queue of the run:

- **Sidekiq:** queues and capsules from your configuration are switched off in the worker. Sidekiq's scheduler still moves any job that is due to its own queue, as every Sidekiq process does.
- **Solid Queue:** the same is true for its dispatcher. A new supervisor also marks jobs as failed whose process is gone.

If the worker runs a job that is not part of the scenario, the result is not a pass.

## Fixtures must be committed

The worker is another process with its own database connection, so it cannot see rows inside an open transaction. Tag RSpec groups with `:jobguard`, or include `JobGuard::MinitestAssertions`, and transactional tests are turned off for that group only.

## Fake external services

Never point a scenario at a real payment, email or webhook service. Use a local fake that counts both attempts and accepted effects. The demo app has one backed by a separate database, and `dependency_failure` scenarios start a small HTTP server for you.

JobGuard does not block outgoing connections by itself. To be certain nothing gets out, run in a container network without internet access. The `offline` service in [compose.yml](https://github.com/naman9271/Jobguard/blob/main/compose.yml) is an example:

```bash
docker compose run --rm offline bash
```

The worker inherits your shell environment. Do not run scenarios in a shell that holds production credentials.

## Stopping workers

`worker_interrupt` and `hard_kill` need `config.allow_destructive_faults = true`. Even then, JobGuard only signals processes that belong to a group it created during the same run.

## Reports

Reports leave out job arguments, endpoints and the messages of exceptions raised by your jobs. Connection URLs, email addresses, tokens, card numbers and the values of secret-looking environment variables are masked. Arrays, hashes and other objects returned by a probe are never printed.

Files from others, such as reports, replay bundles, passports and packs, are read as data with size limits. None of them can run code.

Masking works on patterns, so it can miss things. Add your own with [`config.redact`](configuration.md#reports). Keep real customer data out of test fixtures. `--diagnostics` adds a masked worker log excerpt and keeps the run directory.

## What JobGuard is not

It is not a sandbox. A scenario file is Ruby code that runs with your permissions, so only run files you trust.
