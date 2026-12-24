# Scenario catalogue

Every scenario needs a job and at least one `expect`. A scenario only passes when all of its evidence was seen, the job ended the way you expected, every `expect` held and cleanup worked.

| Scenario | Fault | Expected job outcome by default |
|---|---|---|
| [`baseline`](#baseline) | none | `completed` |
| [`duplicate_replay`](#duplicate_replay) | none | `completed` |
| [`retry_after_failure`](#retry_after_failure) | `:raise_once` | `completed` |
| [`retry_exhaustion`](#retry_exhaustion) | `:raise_always` | `failed` |
| [`concurrent_replay`](#concurrent_replay) | `:barrier` (optional) | `completed` |
| [`transaction_commit`](#transaction_commit) | none | `completed` |
| [`transaction_rollback`](#transaction_rollback) | none | `not_enqueued` |
| [`worker_interrupt`](#worker_interrupt) | `:terminate_worker` | `completed` |
| [`hard_kill`](#hard_kill) | `:kill_worker` | `any` |
| [`dependency_failure`](#dependency_failure) | none | `completed` |

All of them run on Sidekiq, Solid Queue and GoodJob. See [adapter support](adapter-support.md) for versions and differences.

## The builder

| Method | Use |
|---|---|
| `.job(Klass, *args)` or `.job(Klass) { [args] }` | The job. The block form is evaluated once per run, right before the first enqueue, so every delivery gets the same arguments. |
| `.expect(name, equals: x) { }` | An invariant. Also `at_least:`, `at_most:`, `between:` and `satisfies:`. |
| `.fault(type, checkpoint:, error:, attempt:, drain:)` | The failure to inject. |
| `.expect_outcome(outcome)` | `:completed`, `:failed`, `:discarded`, `:lost`, `:not_enqueued` or `:any`. |
| `.expect_attempts(n)` | The exact number of attempts per delivery. |
| `.recovery(:manual)` | Run a manual recovery step if the backend gives up after an interruption. |
| `.timeout(seconds)` | The time limit for this scenario. |
| `.optional` | Treat an unsupported scenario as a skip. |

A block that takes an argument receives observations such as `attempt_count`, `delivery_count`, `job_outcome`, `request_count` and `accepted_effects`.

## Checkpoints

A checkpoint is a named point in your job where a fault can happen:

```ruby
JobGuard.checkpoint(:after_charge) if defined?(JobGuard)
```

It does nothing unless the job runs in a JobGuard worker. `:before_perform` and `:after_perform` always exist and need no change to the job. `:after_perform` is a good first choice, because it simulates a crash after the work is done but before the queue knows about it.

## Evidence

If any item in the middle column is missing, the result is `inconclusive` or `unsupported`, even when every `expect` holds. Every scenario with a delivery also needs to see the job picked up, reach a final state, and run outside the runner process.

| Scenario | Needs | Evidence it must see | What a pass tells you |
|---|---|---|---|
| `baseline` | nothing extra | the common evidence | The setup works and one normal run holds your invariant. |
| `duplicate_replay` | nothing extra | two separate deliveries | A second enqueue after the first has finished does no harm. |
| `retry_after_failure` | a retry policy that covers the error | the fault fired, that attempt failed, the queue ran the same delivery again afterwards | A crash at this checkpoint is safe to retry. Other points in the job are untested. |
| `retry_exhaustion` | a retry policy that ends within the timeout | the fault fired on every attempt, and there was more than one attempt | The policy stops, and what is left behind is what you expect. |
| `concurrent_replay` | a checkpoint both attempts reach | both attempts were at the barrier at once | This overlap is safe. Other interleavings are untested. |
| `transaction_commit` | Active Record | the transaction was held open, then committed | The job was neither visible nor started before the commit. |
| `transaction_rollback` | Active Record | a worker stayed available for the whole window | No job appeared within `negative_window_seconds`. |
| `worker_interrupt` | `allow_destructive_faults` | the job was held, the worker exited after `TERM`, a worker was available afterwards | Your invariant survives a deploy at this point. The report says whether recovery was automatic, manual or absent. |
| `hard_kill` | `allow_destructive_faults` | the job was held, the process is gone, a worker was available afterwards | Your invariant survives this crash once, with this configuration. |
| `dependency_failure` | a job that reads its URL from the environment | the dependency was called, every planned failure was served, the job tried again after the last one, through the queue or with the same method and path | The job recovers from this sequence of answers. |

## baseline

Enqueues the job once and waits for it to finish in a real worker. Use it to prove the setup works.

## duplicate_replay

Delivers the same job twice, one after the other.

```ruby
JobGuard.scenario(:duplicate_replay)
        .job(PaymentJob, order.id)
        .expect("accepted charges", equals: 1) { PaymentCharge.where(order_id: order.id).count }
        .run
```

These are two separate enqueues. It does not show the backend redelivering a job after a crash; `hard_kill` and `worker_interrupt` do that.

## retry_after_failure

Raises once at a checkpoint and waits for the job's own retry policy to run it again.

```ruby
.fault(:raise_once, checkpoint: :after_charge, error: Net::ReadTimeout)
```

The default error is `JobGuard::InjectedFault`, a `StandardError`. If the job only retries on specific errors, pass one of them as `error:`. The worker has to know the class, so define your own error classes in a file the application loads and not in the scenario file.

- No retry policy for that error: `unsupported`.
- The checkpoint was never reached, the job rescued the error, or the retry did not come in time: `inconclusive`.

The report names the retry mechanism, for example `active_job` or `sidekiq`. Sidekiq's own first retry can take 15 to 30 seconds, so give those scenarios a longer timeout.

## retry_exhaustion

Raises on every attempt until the retry policy gives up. Combine it with `expect_attempts` to check the policy itself, and with an `expect` that proves nothing was half done.

A job that never retries is `unsupported` here, because there was no policy to exhaust. If a single attempt is what you want, say so with `.expect_attempts(1)`.

## concurrent_replay

Starts two worker processes, delivers the job twice and holds both attempts at a barrier until the other one arrives.

```ruby
.fault(:barrier, checkpoint: :after_lookup)
```

Put the checkpoint between a check and the write that depends on it. If the attempts never overlap, for example because the job takes a lock before the checkpoint, the result is `inconclusive`. Move the checkpoint in front of the lock to test the lock itself.

## transaction_commit

Enqueues inside a transaction, keeps it open for `transaction_hold_seconds`, then commits.

```ruby
JobGuard.scenario(:transaction_commit)
        .transaction { order.update!(state: "paid") }
        .job(ReceiptJob, order.id)
        .expect("receipts", equals: 1) { order.receipts.count }
```

It fails if a worker could see or start the job before the commit. Use `.transaction(on: SomeRecord)` for another database.

## transaction_rollback

The same, but rolls back and then watches for `negative_window_seconds`. The absence is only proven for that window.

## worker_interrupt

Holds the job at a checkpoint, sends `TERM` to the worker, waits for it to exit, starts a new worker and watches what happens to the job. Needs `allow_destructive_faults`.

With `drain: true` the job is released when the signal is sent, so you can check that it finishes within the shutdown timeout.

## hard_kill

Same, but the process running the job is killed with `KILL`. The default outcome is `any`, because each backend behaves differently and this scenario reports what it saw. Add `.expect_outcome(:completed)` when your application depends on recovery, and `.recovery(:manual)` when you want to test your recovery procedure.

A passing `hard_kill` with job outcome `lost` means your invariant held, not that the work was done. The report says so.

## dependency_failure

Starts a local HTTP server that answers according to a plan, and passes its URL to the worker.

```ruby
JobGuard.scenario(:dependency_failure)
        .job(GatewayPaymentJob, order.id)
        .dependency(env: "PAYMENT_API_URL", plan: [503, :accept_then_drop, :ok])
        .expect("accepted charges", equals: 1, &:accepted_effects)
```

Plan steps are status codes, `:ok`, `:timeout` and `:accept_then_drop`. The last one accepts the request but closes the connection without an answer, which is the case that causes most double charges. Requests with the same `Idempotency-Key` header count as one effect. After the plan ends, every request succeeds. A plan needs at least one failure.

See [recipes](recipes.md) for complete examples.

## Statuses

| Status | Meaning | Exit code |
|---|---|---|
| `passed` | All evidence was seen and everything held. | 0 |
| `failed` | An expectation was violated. | 1 |
| `inconclusive` | Not enough evidence, or out of time. | 3 |
| `unsupported` | This backend, version or configuration cannot run it. | 2, or 0 when `.optional` |
| `infrastructure_error` | Setup, a probe, the report or cleanup broke. | 2 |

With several results the exit code is chosen in the order 2, 3, 1, 0.

## Direct replay

`config.execution_mode = :direct_replay` runs `baseline` and `duplicate_replay` with `perform_now` in the test process. It is quick feedback while writing a job. The report says `direct_replay`, because it proves nothing about the queue.
