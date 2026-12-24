# Troubleshooting

Start with `bundle exec jobguard doctor`. If a run breaks, repeat it with `--diagnostics` to see a masked excerpt of the worker log.

## "RAILS_ENV is not test" or "JOBGUARD_ENABLED=1 is not set"

Set both. The marker confirms that the services are disposable.

## "has no JobGuard ownership marker"

The store was never claimed, or the database was recreated since. Run `jobguard claim`.

Rails recreates the test database by itself when `db/schema.rb` changed since it was last loaded, for example right after `db:migrate`, as soon as `rails_helper` calls `maintain_test_schema!`. Run `bin/rails db:schema:load` first and claim afterwards.

## "already contains data"

`claim` only accepts empty stores. Recreate the database or Redis container, then claim it. Rows left by Rails fixtures count as data. For Redis, keys in any numbered database on the server count, so use a separate Redis and not just another database number.

## "is using ActiveJob::QueueAdapters::TestAdapter"

The test environment still uses a fake adapter. JobGuard puts the requested name in `JOBGUARD_ADAPTER`, so this works for one or several backends:

```ruby
config.active_job.queue_adapter = ENV.fetch("JOBGUARD_ADAPTER", "test").to_sym
```

In RSpec, avoid `type: :job` and `ActiveJob::TestHelper` in these groups, since both swap in the test adapter.

## "Sidekiq is in fake testing mode"

Something required `sidekiq/testing` or called `Sidekiq.testing!`. Call `Sidekiq.testing!(:disable)` before the scenario, or `Sidekiq::Testing.disable!` on versions that do not have it.

## "a database transaction is already open"

The test runs inside a transactional fixture. Tag the RSpec group with `:jobguard` or include `JobGuard::MinitestAssertions`.

## The job raises RecordNotFound

The fixture was not committed, or was created in another database than the worker uses. Create records before calling `.run`, outside any transaction.

## "exited during boot"

The worker could not load your application. Run with `--diagnostics`. Missing environment variables are the usual cause; pass them with `config.worker_env`.

## "the worker process refused to start"

The worker connects to a store that the runner did not approve: a host outside `allowed_hosts`, a store without a marker, or another Redis or database than the one your test process uses. Compare `config.worker_env` and the environment of your shell with what `jobguard doctor` checked.

## "the worker does not know"

The class passed as `error:` is only defined in the scenario file. Move it to a file your application loads.

## Inconclusive: "the worker never reached this checkpoint"

Check the spelling and that the code path runs. Checkpoints inside threads started by the job do not count.

## Inconclusive: "no retry was observed in time"

The retry delay is longer than the scenario timeout. Use a short `wait:` in the job under test or raise `.timeout`. Sidekiq's own retries start after 15 seconds or more. With Sidekiq 7.3.9 or older, check that `connection_pool` is below version 3 in your lockfile. Newer versions stop Sidekiq's scheduler thread, so scheduled jobs and retries never run, in production as well. Sidekiq 7.3.10 sets the right limit. If `retry_on` moves the job to another queue, the worker does not see it. `retry_queue` on a native Sidekiq job is handled, but on an Active Job class it has the same effect.

## Inconclusive: "the attempts never met"

A lock, `limits_concurrency` or an early return kept the two attempts apart. That may be exactly what you want in production, but it means this checkpoint cannot prove it. Move the checkpoint in front of the lock.

## Unsupported: "has no automatic retry"

The job does not retry on the injected error. Pass `error:` with a class the job retries on.

## "the run recorded too many events"

A checkpoint sits in a loop that runs thousands of times, or the job retries without a pause. Move the checkpoint out of the loop or use a smaller fixture.

## Child jobs do not run

The worker only listens to the queue of the current run. Jobs that your job enqueues go to their usual queues and stay there. Test them with their own scenario, and clear those queues yourself.

## GoodJob takes long after a hard kill

GoodJob releases a dead process's jobs when it next cleans up its process records, which takes 30 seconds or more. Use `.timeout(90)`.

## Processes left after a crash

Workers stop on their own when the runner is gone. Run `jobguard cleanup` to clear the leftover queue and run directory.
