# Configuration

```ruby
JobGuard.configure do |config|
  config.adapter = ENV.fetch("JOBGUARD_ADAPTER", "sidekiq").to_sym
  config.allowed_hosts = %w[127.0.0.1 localhost redis postgres]
end
```

Settings are checked and frozen when the block ends. All problems are reported at once. Times are in seconds and must be above 0 and at most 3600.

## What to run

| Setting | Default | Meaning |
|---|---|---|
| `adapter` | none | `:sidekiq`, `:solid_queue` or `:good_job`. `--adapter` on the command line wins. |
| `execution_mode` | `:real_worker` | `:direct_replay` runs the job in the test process and proves nothing about the queue. |
| `worker_env` | `{}` | Extra environment variables for the worker. Reports show the names only. |
| `app_root` | current directory | The Rails application the worker loads. |
| `seed` | random | Recorded in the report. |

## Safety

| Setting | Default | Meaning |
|---|---|---|
| `environment` | `"test"` | No other value is accepted. |
| `allowed_hosts` | `127.0.0.1`, `localhost`, `::1` | Exact host names for Redis and every database. No wildcards. |
| `owner` | name of the Rails application | The project name written to and expected in ownership markers. |
| `require_owned_resources` | `true` | Setting it to `false` is an error. |
| `allow_destructive_faults` | `false` | Needed by `worker_interrupt` and `hard_kill`. |

## Time limits

| Setting | Default | Meaning |
|---|---|---|
| `timeout_seconds` | 30 | Limit for one scenario after the worker is ready. `.timeout(n)` overrides it. |
| `boot_timeout_seconds` | 30 | How long a worker may take to become ready. Raise it for large applications. |
| `shutdown_timeout_seconds` | 2 | How long the backend lets a running job finish after `TERM`. Rounded up to whole seconds, except on Solid Queue. |
| `teardown_timeout_seconds` | 15 | How long JobGuard waits for a worker to exit before it uses `KILL`. |
| `settle_seconds` | 0.5 | How long a failed or discarded job must stay that way before it counts as final. |
| `recovery_window_seconds` | 4 | How long a job must stay gone from the backend before it is reported as `lost` or `missing`. |
| `negative_window_seconds` | 2 | How long `transaction_rollback` watches for a job that should not appear. |
| `transaction_hold_seconds` | 1 | How long the transaction scenarios keep the transaction open after the enqueue. |
| `poll_interval_seconds` | 0.05 | Pause between two looks at the journal and the queue. |

Longer windows make a scenario slower and its evidence stronger. They never turn a timeout into a pass.

## Reports

| Setting | Default | Meaning |
|---|---|---|
| `artifacts_dir` | `"tmp/jobguard"` | Where reports and run directories go. Must be a directory of its own. |
| `write_reports` | `true` | Write one JSON file per scenario. |
| `redact` | `[]` | Extra patterns to mask in reports and output, such as `[/CUST-\d+/]`. |
| `diagnostics` | `false` | Keep the run directory and add a masked excerpt of the worker log. |
