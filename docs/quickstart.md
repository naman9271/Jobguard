# Quickstart

Two ways in: try the demo application, or add JobGuard to your own.

## Try the demo

You need Docker with Compose. From a fresh checkout:

```bash
docker compose run --rm dev bash
```

This starts Redis and PostgreSQL and opens a shell with Ruby. If your user ID is not 1000, build the image first with `env UID=$(id -u) GID=$(id -g) docker compose build dev`.

Inside the shell:

```bash
cd examples/rails_demo
bin/setup
export RAILS_ENV=test JOBGUARD_ENABLED=1
bundle exec jobguard doctor
```

`bin/setup` installs the gems, creates three databases and claims the services for JobGuard. If you have Ruby 3.3 or newer on your machine, run `docker compose up -d --wait` and use the same commands without the `dev` container.

Now run a payment job that is written correctly, and one that is not:

```bash
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/safe_scenarios.rb --only "duplicate delivery"
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/unsafe_scenarios.rb --only "duplicate delivery"
```

The first passes with exit code 0. The second fails with exit code 1:

```text
JobGuard 0.1.0.beta1 | sidekiq 8.1.8 oss | real_worker
Scenario: duplicate_replay / UnsafePaymentJob
Name: duplicate delivery charges once
Run: 20261224005924-cfb709840d (4218 ms)
  Deliveries: 2, attempts observed: 2, job outcome: completed
  ok   payment requests: expected 2, observed 2
  FAIL accepted charges: expected 1, observed 2
  note: Sequential replay enqueues the job twice; it is not the backend redelivering a crashed job.
  Cleanup: complete
FAIL: an expectation was violated
Report: tmp/jobguard/20261224005924-cfb709840d.json

1 scenario(s): 1 failed
```

Both scenarios have the same expectations. The [unsafe job](../examples/rails_demo/app/jobs/unsafe_payment_job.rb) sends a new idempotency key each time, the [safe one](../examples/rails_demo/app/jobs/safe_payment_job.rb) reuses a stable key.

See what happened, keep the failure, and run it again:

```bash
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/unsafe_scenarios.rb --only "duplicate delivery" \
  --format json --output tmp/unsafe.json
bundle exec jobguard timeline tmp/unsafe.json
bundle exec jobguard bundle --report tmp/unsafe.json --output tmp/failures
bundle exec jobguard replay tmp/failures/*.json
```

Other things to try:

| Command | What you get |
|---|---|
| `bundle exec jobguard run --adapter sidekiq --file spec/jobguard/safe_scenarios.rb` | All ten scenarios |
| Same with `--adapter solid_queue` or `--adapter good_job` | The same scenarios on another backend |
| `bundle exec jobguard compare --adapters sidekiq,solid_queue --file spec/jobguard/safe_scenarios.rb --only "killed import"` | What each backend does with a job whose worker was killed |
| `bundle exec jobguard run --adapter sidekiq --file spec/jobguard/workflow_scenarios.rb` | An order that several jobs handle together. The careless one starts the packing jobs twice, so it fails. |
| `bundle exec jobguard chaos spec/jobguard/chaos_experiments.rb --adapter sidekiq --seed 42 --max-scenarios 10` | Generated combinations of faults |
| `bundle exec jobguard migrate assess spec/jobguard/safe_scenarios.rb --from sidekiq --to solid_queue` | What would change with another queue |
| `bundle exec rspec spec/reliability` | The RSpec integration |
| `bundle exec jobguard run ... --format html --output tmp/report.html` | A report you can open offline |

Clean up:

```bash
exit
docker compose down --volumes
```

The databases live in memory and disappear with the containers.

## Add it to your application

You need Ruby 3.3 or newer, Rails 8, and Sidekiq, Solid Queue or GoodJob. Databases must be PostgreSQL or SQLite. See [adapter support](adapter-support.md).

**1. Install.** Bundler only picks a beta when you name it:

```ruby
group :test do
  gem "jobguard", "0.1.0.beta1"
end
```

If that version is not on [RubyGems](https://rubygems.org/gems/jobguard) yet, use a checkout: `gem "jobguard", path: "../jobguard"`.

**2. Use the real queue in tests.** JobGuard passes the adapter name in `JOBGUARD_ADAPTER`. In `config/environments/test.rb`:

```ruby
config.active_job.queue_adapter = ENV.fetch("JOBGUARD_ADAPTER", "test").to_sym
```

Your other tests keep the test adapter.

**3. Start disposable services.** Use a Redis and a database that hold nothing you care about, such as containers, and point `REDIS_URL` and `config/database.yml` at them.

**4. Create a configuration and claim the services.**

```bash
export RAILS_ENV=test JOBGUARD_ENABLED=1
bundle exec jobguard init
bin/rails db:create db:schema:load
bundle exec jobguard claim --adapter sidekiq
bundle exec jobguard doctor --adapter sidekiq
```

`--adapter` is what sets `JOBGUARD_ADAPTER` on the command line, so pass it every time. If your services are not on `localhost`, add their host names to `allowed_hosts` in the new file. The new file reads the adapter from `JOBGUARD_ADAPTER` too, with Sidekiq as the default. `claim` only accepts empty stores. Run it before anything adds rows, and again whenever the databases are recreated. `db:prepare` also loads your seeds into a new database, which is why it is not used here.

**5. Write a scenario.**

```ruby
RSpec.describe PaymentJob, :jobguard do
  it "charges once when delivered twice" do
    order = Order.create!(amount_cents: 4_200)

    result = JobGuard.scenario(:duplicate_replay)
                     .job(PaymentJob, order.id)
                     .expect("accepted charges", equals: 1) { FakeGateway.charges_for(order).count }
                     .run

    expect(result).to be_reliable
  end
end
```

Add `require "jobguard/rspec"` and `require_relative "jobguard/config"` to `spec/rails_helper.rb`, below the line that loads your application. Then run it with the real queue:

```bash
JOBGUARD_ADAPTER=sidekiq bundle exec rspec spec/reliability/payment_job_spec.rb
```

For Minitest, require `jobguard/minitest`, include `JobGuard::MinitestAssertions` and use `assert_reliable result`.

`FakeGateway` stands for your own fake of the external service. It has to store its data where both the test and the worker can see it, such as a table.

**6. Add a checkpoint** where a crash would hurt, and test a retry there:

```ruby
def perform(order_id)
  order = Order.find(order_id)
  FakeGateway.charge(order)
  JobGuard.checkpoint(:after_charge) if defined?(JobGuard)
  order.update!(state: "paid")
end
```

```ruby
JobGuard.scenario(:retry_after_failure)
        .job(PaymentJob, order.id)
        .fault(:raise_once, checkpoint: :after_charge)
        .expect("accepted charges", equals: 1) { FakeGateway.charges_for(order).count }
        .run
```

**7. Watch for changes.** Save a report as the baseline, and compare later runs with it:

```bash
bundle exec jobguard run --adapter sidekiq --file spec/jobguard/payment_scenarios.rb --format json --output spec/jobguard/baseline.json
bundle exec jobguard drift --adapter sidekiq --baseline spec/jobguard/baseline.json --scenario spec/jobguard/payment_scenarios.rb
```

For common jobs there are ready-made [scenario packs](scenario-packs.md). The [scenario catalogue](scenario-catalogue.md) lists the rest. If something does not work, see [troubleshooting](troubleshooting.md).
