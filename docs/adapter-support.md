# Adapter support

## Tested combinations

These exact combinations ran the full integration suite: every scenario with safe and unsafe jobs, the adapter contract, and the safety and cleanup tests.

| Tuple | Ruby | Rails | Sidekiq OSS | Solid Queue | GoodJob |
|---|---|---|---|---|---|
| Reference | 3.4.13 | 8.1.4.1 | 8.1.8 | 1.7.2 | 4.24.3 |
| Oldest | 3.3.14 | 8.0.5.2 | 7.3.10 | 1.1.5 | 4.0.3 |
| Newest Ruby | 4.0.10 | 8.1.4.1 | 8.1.8 | 1.7.2 | 4.24.3 |

All with Redis 7, PostgreSQL 17 and Linux x86-64, on 25 December 2026 in local containers and in [CI on GitHub](https://github.com/naman9271/Jobguard/actions/runs/51662851433). CI also ran the reference versions on Linux arm64.

| Requirement | Minimum | What happens below it |
|---|---|---|
| Ruby | 3.3 | The gem does not install |
| Sidekiq | 7.3.0 | Refused |
| Solid Queue | 1.1.0 | Refused |
| GoodJob | 4.0.0 | Refused |

Versions in between, or newer, run with a note in the report that they are not in the tested list. `jobguard capabilities` shows what applies to your bundle.

## Differences that show up in results

| | Sidekiq OSS | Solid Queue | GoodJob (experimental) |
|---|---|---|---|
| Native job classes | Active Job and `Sidekiq::Job` | Active Job | Active Job |
| Retries | Active Job's `retry_on`, or Sidekiq's own, reported separately | Active Job's `retry_on` | Active Job's `retry_on` |
| Unfinished job after `TERM` | Pushed back to Redis, runs again | Released, runs again | Unlocked, runs again |
| Job outcome after `KILL` | `lost` | `failed`, needs a manual retry | `completed`, after 30 seconds or more |
| `.recovery(:manual)` does | A new enqueue, or a retry from the dead set | Solid Queue's own retry of the failed job | Usually nothing, recovery is automatic |
| Enqueue inside a transaction | Visible before the commit | Depends on the database, see below | Hidden until the commit |

The kill row is what the suite observed with the versions above. It is not a guarantee from these projects.

## Notes per backend

**Sidekiq.** `retry_queue` and `retry_on queue:` are followed: the job is retried on the queue of the run, and the report says which queue it asked for. Redis has to be a single dedicated instance. Sentinel, Cluster, Pro and Enterprise are refused. Every scenario starts `sidekiq` with your application, one queue and an empty configuration file, so queues and capsules from `config/sidekiq.yml` do not apply.

**Solid Queue.** The suite uses a separate queue database, where an enqueue is visible before your transaction commits. With a shared database it follows the transaction, which has its own test. The report names the topology. The worker runs its own supervisor and dispatcher, and recurring tasks are off.

**GoodJob.** Execution mode must be `:external`. Cron is off. It is experimental because nobody outside the project has asked for it or tried it yet, see [ADR-010](decisions/010-good-job.md).

## Databases

| Database | Tested with |
|---|---|
| PostgreSQL | all three backends |
| SQLite | Solid Queue, and Sidekiq with an application on SQLite. Files only, no in-memory databases. GoodJob needs PostgreSQL. |

The marker of an SQLite database is a view, which `db/schema.rb` ignores. SQLite allows one writer at a time, so `concurrent_replay` can hit a locked database that you would not see on PostgreSQL. Test on the database you use in production.

## Other queues

None of these has been asked for, so none is supported. The [adapter guide](adapter-authoring.md) and the contract suite are open to them.

| Queue | Last release seen on 24 December 2026 | What an adapter would need |
|---|---|---|
| Delayed Job | 4.2.0 | One table, similar to GoodJob. The simplest candidate. |
| Que | 2.4.1 | PostgreSQL advisory locks and its own retry rules |
| Resque | 3.3.1 | No retries without a plugin, and a fork for each job |
| Shoryuken | 7.0.4 | Amazon SQS or an emulator, which cannot be claimed like a local store |

## Direct replay

The `direct` adapter runs `baseline` and `duplicate_replay` in the test process. Its results are labelled `direct_replay` and say nothing about a queue.

## Not supported

- Windows. Process groups are missing, so real workers are refused.
- macOS has not been tested on real backends. 400 of 403 unit tests pass there. Finding leftover processes with `jobguard cleanup` relies on `/proc`, which only Linux has.
- Processors other than x86-64 and arm64 have not been tested.
- MySQL. It has no place for an ownership marker that holds for a whole database and that no table dump would copy. This applies to every database in `database.yml`, not only the queue.
- Workers on another machine.

## Support window

Ruby and Rails versions are supported while upstream maintains them. Rails 8.0 reaches its end of life on 31 January 2027 and Ruby 3.3 in March 2027. Support for each ends in the first minor release after that.
