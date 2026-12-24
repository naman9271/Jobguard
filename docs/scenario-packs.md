# Scenario packs

A pack is a YAML file with a set of scenarios for one kind of job. You say which job to test and how to count its effects, and the pack supplies the failures.

```bash
bundle exec jobguard scenarios list
bundle exec jobguard run --adapter sidekiq --pack payments
```

The gem comes with `payments`, `webhooks`, `email`, `ecommerce`, `transactions`, `external_api`, `files`, `workflows` and `migration`.

## Connect a pack to your job

Create `spec/jobguard/packs/payments.rb`, or the same under `test/`:

```ruby
JobGuard.pack(:payments) do |check|
  order = Order.create!(amount_cents: 4_200)
  check.job(PaymentJob, order.id)
       .set(after_charge: "after_charge")
       .accepted { FakeGateway.charges_for(order).count }
       .state("paid", equals: true) { order.reload.paid? }
end
```

The block runs once for each scenario, so every scenario gets its own order.

| Method | Use |
|---|---|
| `.job(Klass, *args)` | The job to test |
| `.set(name: value)` | A parameter of the pack, such as the name of your checkpoint. `scenarios list` shows them. |
| `.accepted { }` | Counts the effects that really happened, such as accepted charges |
| `.path("/charges")` | The request that is the effect, when the pack uses a local server and you count with `.accepted` or the job sends other requests too |
| `.requests { }`, `.keys { }` | Optional: all requests sent, and the idempotency keys they used |
| `.state(name, equals: x) { }` | What your own records should say after the job completed |
| `.expect(name, equals: x) { }` | Anything that must hold in every scenario, also after a failure |
| `.transaction { }` | The work to do in the transaction, for packs with transaction scenarios |
| `.workflow { \|flow\| }` | The steps, for packs with workflow scenarios |

When a scenario ends with the job failing or never running, `accepted` is expected to be 0 and `state` is not checked. Use `.expect` for what must be true then.

## Write your own

Put it in `spec/jobguard/packs/NAME.yml`:

```yaml
name: invoices
version: 1
summary: An invoice is sent once
requires:
  jobguard: ">= 0.1.0"
backends: [sidekiq, solid_queue]
parameters:
  after_send:
    type: checkpoint
    summary: the checkpoint right after the invoice was sent
limits:
  timeout_seconds: 60
scenarios:
  - id: twice
    title: an invoice delivered twice is sent once
    scenario: duplicate_replay
    idempotent: email
  - id: crash-after-send
    scenario: retry_after_failure
    idempotent: email
    fault: { type: raise_once, checkpoint: "${after_send}" }
    after: "${after_send}"
```

`after` says that this checkpoint comes after the effect. Without it, a failure there does not prove that the work was repeated, and the result is `inconclusive`.

A scenario can also have `deliveries: { count, concurrent }`, `dependency: { env, plan }`, `attempts`, `outcome`, `recovery`, `times` and `timeout`. Parameters are of type `checkpoint`, `integer`, `number` or `variable`.

```bash
jobguard scenarios validate spec/jobguard/packs
```

This finds unknown keys, scenarios and faults, repeated names, undeclared parameters and a wrong JobGuard version. `run --pack` makes the same checks and refuses a pack with problems.

## Trust

The YAML file is data. It cannot contain code or Ruby objects. The `.rb` file next to it is code that runs with your permissions, so read it like any other code before you run it. JobGuard has no command that downloads packs, and it only looks in the gem and in your application.

A pack with `terminate_worker` or `kill_worker` still needs `allow_destructive_faults` in your configuration.
