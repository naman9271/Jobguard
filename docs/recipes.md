# Recipes

Common jobs, what usually goes wrong with them, and a scenario that shows it. The jobs named here are in the [demo app](../examples/rails_demo/README.md), each next to a broken version that fails the same scenario.

A pattern below is a starting point for a test, not proof that your integration is correct. Read your provider's own rules on idempotency keys and how long they are kept.

## A payment that must be taken once

**Risk:** the charge succeeds, the job crashes before saving that, and the retry charges again.

**Pattern:** use a key that belongs to the order, not to the attempt.

```ruby
JobGuard.scenario(:retry_after_failure)
        .job(SafePaymentJob, order.id)
        .fault(:raise_once, checkpoint: :after_charge)
        .expect("accepted charges", equals: 1) { FakePaymentProvider.accepted_charges_for(order.reference) }
        .run
```

Count accepted effects, not requests. A second request with the same key is fine.

## An email that must be sent once

**Risk:** the email goes out, the job fails afterwards, and the retry sends it again.

**Pattern:** the job writes a row to an outbox table with a unique key, and a separate process sends it. A retry then finds the row already there.

```ruby
JobGuard.scenario(:retry_after_failure)
        .job(ConfirmationEmailJob, order.id)
        .fault(:raise_once, checkpoint: :after_perform)
        .expect("emails in the outbox", equals: 1) { OutboxEmail.where(order: order).count }
        .run
```

`:after_perform` needs no change to the job. `ActionMailer::Base.deliveries` does not work as a probe, because the mail is recorded in the worker process and your test runs in another one.

This checks the job. The process that empties the outbox can still send twice and needs its own scenario.

## A webhook that the receiver may already have

**Risk:** the receiver accepts the event but the connection drops before the answer arrives.

**Pattern:** send the ID of the event as the idempotency key.

```ruby
JobGuard.scenario(:dependency_failure)
        .job(WebhookJob, "event-1")
        .dependency(env: "WEBHOOK_URL", plan: %i[accept_then_drop ok])
        .expect("requests", equals: 2, &:request_count)
        .expect("accepted events", equals: 1, &:accepted_effects)
        .run
```

This only helps if the receiver respects the key. The local server in this scenario does.

## A record that two workers may create

**Risk:** both workers check, both see nothing, both create it.

**Pattern:** a unique index, or a lock taken before the check.

```ruby
JobGuard.scenario(:concurrent_replay)
        .job(LockedReceiptJob, order.id)
        .fault(:barrier, checkpoint: :before_lock)
        .expect("receipts", equals: 1) { order.receipts.count }
        .run
```

In a job without a lock, put the checkpoint between the check and the write. In a job with one, put it in front of the lock, or the two attempts never meet and the result is `inconclusive`.

## A long import during a deploy

**Risk:** the worker is stopped halfway and the import starts again from the first row.

**Pattern:** save the position in the same transaction as the rows.

```ruby
JobGuard.scenario(:worker_interrupt)
        .job(ResumableImportJob, import.id)
        .fault(:terminate_worker, checkpoint: :after_batch_commit)
        .recovery(:manual)
        .expect("imported rows", equals: 12) { import.imported_rows.count }
        .run
```

Needs `config.allow_destructive_faults = true`. Whether the job runs again by itself depends on the backend, see [adapter support](adapter-support.md). `.recovery(:manual)` lets JobGuard run it again when the backend does not, and the report says that it did.

## A job enqueued inside a transaction

**Risk:** the worker starts before the commit and does not find the record, or runs although the transaction was rolled back.

**Pattern:** `self.enqueue_after_transaction_commit = true` in the job.

```ruby
JobGuard.scenario(:transaction_commit)
        .transaction { order.update!(state: "paid") }
        .job(DeferredReceiptJob, order.id)
        .expect("receipts", equals: 1) { order.receipts.count }
        .run
```

## An order that several jobs handle

**Risk:** the first job fails after it enqueued the others, and its retry enqueues them again.

**Pattern:** record which steps were started, in the same transaction as the work.

```ruby
JobGuard.scenario(:workflow)
        .job(FulfilOrderJob, order.id)
        .fault(:raise_once, checkpoint: :after_perform)
        .workflow do |flow|
          flow.step PackItemJob, times: 3, from: FulfilOrderJob
          flow.step ShipOrderJob, from: PackItemJob
        end
        .expect("parcels", equals: 3) { Parcel.where(order: order).count }
        .run
```

## Retries that run out

**Risk:** the job gives up halfway, and nobody notices that the order is neither paid nor cancelled.

```ruby
JobGuard.scenario(:retry_exhaustion)
        .job(LimitedRetryJob, order.id)
        .fault(:raise_always, checkpoint: :before_update)
        .expect_attempts(3)
        .expect("order state", equals: "pending") { order.reload.state }
        .run
```

`jobguard retries --job LimitedRetryJob` shows which rules apply to a job.

## Changing the queue backend

Run the same scenario file on both backends with `jobguard migrate assess`. The [migration guide](migration.md) explains how to read the result.
