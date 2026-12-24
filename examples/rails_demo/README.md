# JobGuard demo

A small Rails app with pairs of jobs: one written carefully, one with a common mistake. The [quickstart](../../docs/quickstart.md) shows how to run it.

| Careful | Mistake | What goes wrong |
|---|---|---|
| `SafePaymentJob` | `UnsafePaymentJob` | A new idempotency key for every attempt, so a retry charges again |
| `LockedReceiptJob` | `RacyReceiptJob` | A check without a lock, so two workers both create a receipt |
| `ResumableImportJob` | `RestartingImportJob` | No saved position, so an interrupted import repeats rows |
| `DeferredReceiptJob` | `PrematureReceiptJob` | Enqueued before the commit, so the worker sees old data |
| `ConfirmationEmailJob` | `RepeatedEmailJob` | No unique key in the outbox, so a retry sends a second email |
| `WebhookJob` | `KeylessWebhookJob` | A new key per attempt, so the receiver handles the event twice |
| `GatewayPaymentJob` | the same with `stable_key: false` | A dropped response leads to a second charge |
| `FulfilOrderJob` | `CarelessFulfilOrderJob` | A retry enqueues the packing jobs again |

`FakePaymentProvider` keeps its own database, like a real provider would, and counts requests and accepted charges separately. No request leaves your machine, and the app also runs without internet access: use `docker compose run --rm offline bash` after the gems are installed. The jobs show a pattern for testing, not a complete payment integration.

Scenarios are in `spec/jobguard`. `safe_scenarios.rb` and `unsafe_scenarios.rb` are the place to start. `workflow_scenarios.rb`, `fault_scenarios.rb`, `chaos_experiments.rb`, `pack_scenarios.rb` and `retry_scenarios.rb` show one feature each. `edge_scenarios.rb` and the jobs in `app/jobs/edge_cases` only serve JobGuard's own tests. `recipe_scenarios.rb` holds the email and webhook jobs, careful and careless together, so two of its four scenarios fail on purpose. `premature_scenarios.rb` fails on Sidekiq and on Solid Queue with a separate database, and passes on GoodJob, because GoodJob's jobs are part of the same transaction.
