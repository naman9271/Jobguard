# JobGuard — Product Requirements & Engineering Specification

**Version:** 0.1 (planning baseline)  
**Date:** 24 December 2026  
**Proposed project owner:** Naman Jain  
**Status:** Concept and implementation plan; no features have been implemented or tested as part of this document.  
**Working name:** JobGuard (RubyGems name, trademark and GitHub namespace availability must be checked).  
**Proposed license:** MIT  
**Target:** An open-source, test-only reliability toolkit for Ruby background jobs, initially focused on Rails Active Job, Sidekiq OSS and Solid Queue.

> **Funding constraint:** The Gem Fellowship funds maintenance and improvement of existing Ruby projects, not seed funding for a new project. This specification is a roadmap for building a useful, independently adopted project and potentially applying for a future grant if eligible. For the 2027 cycle, a separately scoped contribution to an existing project with documented maintainer support is the appropriate route. No grant, adoption, or selection outcome is guaranteed.

## Table of contents

1. [Executive summary](#1-executive-summary)
2. [Problem, evidence and positioning](#2-problem-evidence-and-positioning)
3. [Users and use cases](#3-users-and-use-cases)
4. [Objectives, scope and success criteria](#4-objectives-scope-and-success-criteria)
5. [Functional requirements](#5-functional-requirements)
6. [Developer experience and public API](#6-developer-experience-and-public-api)
7. [System architecture](#7-system-architecture)
8. [Execution model and scenario semantics](#8-execution-model-and-scenario-semantics)
9. [Adapter specifications](#9-adapter-specifications)
10. [Isolation, security and operational safety](#10-isolation-security-and-operational-safety)
11. [Reporting and observability](#11-reporting-and-observability)
12. [Repository and technical stack](#12-repository-and-technical-stack)
13. [Testing and quality requirements](#13-testing-and-quality-requirements)
14. [Implementation roadmap and backlog](#14-implementation-roadmap-and-backlog)
15. [Final deliverables and acceptance checklist](#15-final-deliverables-and-acceptance-checklist)
16. [Release, documentation and maintenance](#16-release-documentation-and-maintenance)
17. [Community validation and adoption](#17-community-validation-and-adoption)
18. [Funding plan and grant deliverables](#18-funding-plan-and-grant-deliverables)
19. [Risks, decisions and open questions](#19-risks-decisions-and-open-questions)
20. [References](#20-references)

---

## 1. Executive summary

### 1.1 What JobGuard is

JobGuard is a Ruby development dependency that helps application teams test the reliability of their background jobs against actual queue implementations. It provides reproducible failure scenarios, observable application-level assertions, test isolation, and a common vocabulary for comparing behaviour across queue backends.

Its primary question is: **If a background job fails, runs twice, or is interrupted, does my application still behave correctly?**

The initial product is a Ruby gem and command-line runner, not a hosted dashboard. It should integrate into existing Rails test suites and CI pipelines, with RSpec support first and Minitest support by the stable release. Developers own their business-specific assertions; JobGuard orchestrates experiments and reports results.

### 1.2 One-line positioning

> Reliability tests for Ruby background jobs, with real workers, controlled failure scenarios and application-level assertions.

### 1.3 What makes it useful

- Detect duplicate durable side effects such as repeated charges, notifications, or database records.
- Exercise retry behaviour rather than only asserting that a job was enqueued.
- Compare the same job's observable behaviour against different queue adapters, without pretending their delivery guarantees are identical.
- Make real-worker tests practical through bounded execution, reproducible fixtures and isolated infrastructure.
- Help teams validate migration assumptions before changing queue systems.
- Produce evidence that can be reviewed in pull requests and CI, without uploading application data to an external service.

### 1.4 Product principles

1. **Correctness over green dashboards.** Missing evidence must never be reported as a pass.
2. **Real execution where claimed.** Distinguish direct invocation, replay, actual queue execution and actual worker termination.
3. **Safe by default.** Test-only execution and disposable infrastructure; no production credentials or live side effects.
4. **Small core, explicit adapters.** No dependency on every queue backend for every user.
5. **Complement, not replace, existing frameworks.** JobGuard is a reliability test harness, not a job processor.
6. **Transparent limitations.** Test outcomes apply to the exact versions, configurations, data and scenario exercised.
7. **Community-first development.** Validate the need before building a large abstraction.

## 2. Problem, evidence and positioning

### 2.1 The reliability gap

A conventional test may verify that a job was queued with the correct arguments or that its `perform` method succeeds in isolation. Neither necessarily establishes that the real worker, serialization, retry scheduler, process lifecycle, transaction handling, middleware and external side effects work together correctly.

A typical failure sequence is:

1. An application enqueues a job that calls a payment service.
2. A worker performs the external operation.
3. A failure occurs before local bookkeeping or queue completion.
4. A retry or manual recovery may cause the operation to run again. In other configurations, the work may instead be lost or remain failed.
5. If the application does not use appropriate idempotency keys or transactional safeguards, the business operation may be duplicated or left incomplete.

JobGuard tests these risks against explicit application invariants. It does not automatically fix jobs or provide exactly-once processing.

### 2.2 Evidence from the ecosystem

| Evidence | Why it matters | Implication for JobGuard |
|---|---|---|
| [Solid Queue issue #711][1] | A developer requested improved support for using the real queue in tests. | Start with a practical real-worker testing workflow and publish reproducible examples. |
| [Rails testing guide][2] and [Active Job guide][3] | Test adapters and real execution serve different purposes; transaction boundaries affect visibility. | Keep lightweight tests and worker integration suites separate. |
| [Sidekiq testing documentation][4] | Sidekiq supports fake, inline and real enqueue behaviour; test modes require deliberate configuration. | Detect accidental fake mode and verify the worker actually ran. |
| [Sidekiq reliability and deployment documentation][5][6] | Recovery behaviour depends on fetch strategy and shutdown timing. | Report possible loss, replay or unknown outcomes; do not promise automatic recovery after a hard kill. |
| [GitLab idempotent job guidance][7] | A production Ruby application explicitly tests repeated job execution. | Provide reusable, application-specific side-effect assertions. |
| [GoodJob documentation][8] | Inline and external execution differ, and interrupted execution may be recovered. | Support real external workers and backend-specific recovery policies later. |
| [Solid Queue documentation][9] | Concurrency controls, queue databases and failed jobs have backend-specific behaviour. | Treat transaction and concurrency configuration as part of each scenario. |

This is evidence of real engineering problems, not proof of market size or willingness to adopt a new gem. The first milestone must test that assumption with users and maintainers.

### 2.3 Existing tools and alternatives

| Alternative | Strength | JobGuard's proposed complementary role |
|---|---|---|
| Active Job test helpers | Convenient Rails-level assertions and test execution | Run selected scenarios against actual queue/worker processes. |
| Sidekiq test modes | Efficient native job testing | Orchestrate real-worker scenarios and capture durable effects. |
| [RSpec Sidekiq][10] | Familiar Sidekiq-specific matchers | Reusable reliability scenarios and explicit adapter capability reporting. |
| Backend-native integration tests | Accurate framework-specific semantics | Application-facing test harness with repeatable setup and teardown. |
| GitLab-style shared examples | Simple, application-specific idempotency tests | A portable equivalent with configurable probes and optional real queue execution. |
| [Mission Control Jobs][11] | Operational inspection and administration | Pre-deployment testing rather than production administration. |
| [Shopify Job Iteration][12] | Resumable long-running jobs | Verify that application-level recovery actually meets expectations. |

**Competitive validation task:** search RubyGems, Ruby Toolbox and GitHub for real-worker testing, background job idempotency tests, fault injection and adapter compatibility tools. Record at least five relevant alternatives, their current capabilities, and what gap remains. Prefer extending an existing project if it already covers the core need. Do not claim JobGuard is the first or only solution without evidence.

## 3. Users and use cases

### 3.1 Target users

| Persona | Problem | Desired outcome |
|---|---|---|
| Rails backend developer | Unit tests pass but a retry duplicates an effect | Express an invariant and reproduce a retry locally. |
| SaaS engineering team | Payment, email or export jobs fail unpredictably | Run a bounded reliability suite before releases. |
| Platform/DevOps engineer | Deployments or worker restarts disrupt jobs | Verify recovery behaviour in disposable workers. |
| Queue migration team | Sidekiq and Solid Queue differ in semantics | Identify incompatible expectations before migration. |
| Open-source gem maintainer | Need a repeatable integration fixture | Reuse adapter contracts and minimal example apps. |

### 3.2 Primary use cases

- **Payments:** Two attempts with the same order ID must cause exactly one accepted charge in a test double; the order eventually reflects the expected state.
- **Email:** Repeated execution must satisfy the application's explicit send policy, verified in a local mail sink or durable outbox.
- **Data processing:** A job rerun after partial progress must not duplicate imported rows or incorrectly advance a checkpoint.
- **Webhook delivery:** Retry attempts preserve the idempotency key; the local HTTP fixture captures request and accepted-effect counts separately.
- **Deployment recovery:** A worker is gracefully stopped, or a disposable worker is killed in an advanced scenario; the report identifies completed, retried, failed, missing or unresolved work.
- **Queue migration:** The same scenario is run in separately booted Sidekiq and Solid Queue apps/configurations; differences are reported rather than flattened.

### 3.3 User stories

| ID | User story | Acceptance signal |
|---|---|---|
| US-01 | As a developer, I can run my job twice with the same logical inputs. | A deliberately duplicate-producing fixture fails; an idempotent fixture passes. |
| US-02 | As a developer, I can cause a controlled transient failure. | The report distinguishes attempts from completed effects and confirms retry evidence. |
| US-03 | As a developer, I can run a real queue worker without using production infrastructure. | The runner refuses an unsafe environment and cleans up only its resources. |
| US-04 | As a reviewer, I can see why a test failed. | A redacted report contains the invariant, observed value, expected value and evidence. |
| US-05 | As a platform engineer, I can compare backends. | A report exposes version/configuration differences and unsupported scenarios. |
| US-06 | As a contributor, I can add a backend with documented capabilities. | The adapter passes a shared contract test suite. |

## 4. Objectives, scope and success criteria

### 4.1 Release boundaries

| Scope | MVP / 0.1 | Beta / 0.2–0.3 | Stable / 1.0 |
|---|---|---|---|
| Framework | Rails Active Job; RSpec | Native Sidekiq jobs if validated | Minitest + supported native job paths |
| Backends | Sidekiq OSS, then Solid Queue | Solid Queue hardened; GoodJob spike | GoodJob if contract and compatibility gates pass |
| Scenarios | Real-worker baseline, duplicate replay, controlled exception/retry | Concurrent replay, commit/rollback, graceful shutdown | Opt-in hard-kill observation and recovery, adapter comparison |
| Interface | Ruby API; minimal CLI | JSON, JUnit, richer CLI | Stable API, CI template, migration report |
| Infrastructure | Local disposable PostgreSQL and Redis | Per-run isolation and CI reproducibility | Documented compatibility and platform policy |
| Documentation | Quickstart and one example app | Scenario recipes and troubleshooting | Complete docs, migration and adapter author guides |

The MVP is **not** required to simulate network partitions, support every job system, or build a frontend. If Solid Queue integration takes longer than expected, publish an explicitly Sidekiq-only alpha rather than claiming unsupported functionality.

### 4.2 Non-goals

- A replacement for Sidekiq, Solid Queue, GoodJob or Active Job.
- A production chaos-testing tool, monitoring service or queue migration executor.
- Guaranteed exactly-once execution, automatic application idempotency or loss-free processing.
- Static proof of correctness for arbitrary Ruby code.
- Automatic inspection of all side effects without user-provided probes.
- Automatic translation of serialized jobs or moving production queues.
- Support for paid backend extensions without a separately documented, licensed test environment.
- AI-generated fixes, an LLM dependency, or telemetry sent to a cloud service by default.

### 4.3 Measurable success targets

These are proposed targets, not achieved metrics.

| Area | Target / release gate |
|---|---|
| Reliability | Known-good and intentionally broken fixture variants produce the expected result for each supported scenario. |
| Reproducibility | 30 consecutive runs of the core integration suite without unexplained flaky results on the reference CI environment. |
| Isolation | Zero observed cross-run queue or database contamination in an isolation regression suite. |
| Teardown | No owned worker processes or containers remain after normal completion or injected runner exceptions in the teardown suite. |
| Time bounds | Each scenario has a finite deadline; a local duplicate replay example should aim for under 10 seconds after warm services, measured rather than promised. |
| Ease of use | A new Rails developer can follow the quickstart from a clean checkout and run a first scenario in under 15 minutes, excluding unusually slow dependency downloads. |
| Adoption | Interview 5+ relevant developers, secure 2 independent trial users before broadening scope, aim for 3 independent real application pilots before 1.0. |
| Maintenance | CI passes on the published support matrix; release notes and known limitations are complete. |

## 5. Functional requirements

Priority legend: P0 = MVP required; P1 = stable release candidate; P2 = optional/future.

| ID | Priority | Requirement | Acceptance criteria |
|---|---|---|---|
| FR-01 | P0 | Explicit configuration and safety preflight | Refuse non-test Rails environment, unapproved endpoints and unverified resource ownership. |
| FR-02 | P0 | Job target selection | Accept a supported Active Job class and arguments; reject invalid or unserializable inputs with actionable errors. |
| FR-03 | P0 | Real-worker baseline | Enqueue through the backend; capture worker-side start/finish evidence with the same run correlation ID. |
| FR-04 | P0 | Sequential duplicate replay | Enqueue equivalent logical inputs twice using separate delivery attempts; verify user-defined effect invariants. |
| FR-05 | P0 | Controlled transient failure | Fixture fails a defined attempt, records the failure, and exercises a documented real retry policy where supported. |
| FR-06 | P0 | Application-level probes | Evaluate durable state, effect count or custom predicate in the runner after relevant completion. |
| FR-07 | P0 | Sidekiq OSS adapter | Real Redis enqueue + external worker; distinguish native retries from Active Job retries. |
| FR-08 | P0 | Solid Queue adapter | Real SQL-backed enqueue + external worker; document supported database topology and retry behaviour. |
| FR-09 | P0 | Bounded execution | Monotonic deadline, readiness detection, bounded polling and process teardown; no indefinite waits. |
| FR-10 | P0 | RSpec integration | Failed assertions fail the example; infrastructure errors remain distinguishable in report. |
| FR-11 | P0 | Human and JSON results | Include outcome, configuration, evidence and redacted diagnostic fields; explicit schema version. |
| FR-12 | P0 | Local CLI | Validate configuration, list capabilities and run scenarios from a user-authored Ruby file. |
| FR-13 | P0 | Reproducible demo | Clean sample Rails app, one idempotent and one deliberately broken job, documented commands. |
| FR-14 | P1 | Concurrent replay | Coordinate two workers using an explicit barrier; verify actual overlap or return inconclusive. |
| FR-15 | P1 | Transaction scenario | Verify committed versus rolled-back enqueue behaviour using separate database connections and explicit configuration. |
| FR-16 | P1 | Graceful interruption | Signal an owned worker after a durable checkpoint; report recovery under documented policy. |
| FR-17 | P1 | Hard-kill experiment | Separate opt-in, disposable worker, checkpoint evidence, no promise of replay; classify lost/failed/unresolved observations. |
| FR-18 | P1 | Backend capability registry | Unsupported scenarios are not silently skipped or passed. |
| FR-19 | P1 | GoodJob adapter | External execution with PostgreSQL; contract tests and explicit capability matrix. |
| FR-20 | P1 | Minitest and JUnit | Same outcome semantics as RSpec; CI artifacts parse correctly. |
| FR-21 | P1 | Cross-adapter comparison | Run independently booted configurations and compare scenario/invariant results without cross-run interference. |
| FR-22 | P1 | Safe CI workflow | Document service setup, secrets avoidance, artifact redaction and fork PR safety. |
| FR-23 | P2 | Controlled HTTP/network failure | Local fixture proxy only; deterministic fault plan with no external internet dependency. |
| FR-24 | P2 | Additional queue adapters | Only after demonstrated user demand and documented public integration interfaces. |
| FR-25 | P2 | HTML report | Offline static report, escaped user-controlled content, no remote assets required. |

## 6. Developer experience and public API

All JobGuard APIs below are **proposed interfaces**, not working code. Commands become valid only after implementation and publication under an available name. Examples use fake application data and local fixtures.

### 6.1 Installation and onboarding

```bash
# Project author: scaffold a gem locally after confirming the name.
bundle gem jobguard --test=rspec

# Future consumer: after the gem is published.
bundle add jobguard --group test
bundle exec jobguard doctor
bundle exec jobguard capabilities
bundle exec jobguard run --file spec/jobguard/payment_scenarios.rb --adapter sidekiq
```

Quickstart flow:

1. Install the gem in the test group.
2. Start dedicated local services using a documented example Compose configuration.
3. Configure the test app with dedicated database and queue endpoints.
4. Define a scenario and business-level assertion.
5. Run a preflight command, then the scenario.
6. Inspect the result and fix application behaviour if needed.

No generator should silently modify production initializers or write credentials. An optional `init` command may generate a commented test configuration after explicit approval and must not overwrite files by default.

### 6.2 Configuration

```ruby
# spec/jobguard/config.rb — proposed DSL
JobGuard.configure do |config|
  config.environment = "test"
  config.adapter = :sidekiq
  config.timeout_seconds = 30
  config.poll_interval_seconds = 0.05
  config.artifacts_dir = "tmp/jobguard"
  config.execution_mode = :real_worker
  config.allow_destructive_faults = false
  config.allowed_hosts = ["127.0.0.1", "localhost", "redis", "postgres"]
  config.require_owned_resources = true
end
```

Explicit configuration beats implicit defaults. Credentials come from environment variables provided to the isolated test app, never from the report. A hostname allowlist is an additional safeguard, not proof of resource ownership. Effective configuration is validated and sanitized before printing.

### 6.3 Scenario API: sequential duplicate replay

```ruby
# Example application test: proposed JobGuard API
RSpec.describe "PaymentJob reliability" do
  it "does not charge an order twice" do
    order = create_committed_test_order

    result = JobGuard.scenario(:duplicate_replay, adapter: :sidekiq)
      .job(PaymentJob, order.id)
      .expect("accepted charges", equals: 1) {
        TestPaymentLedger.where(order_id: order.id).count
      }
      .run

    expect(result).to be_success
  end
end
```

The fixture creation method and `TestPaymentLedger` are user/application-defined, not built-in JobGuard features. The fixture must be visible to the worker process; the example group must not wrap it in a transaction invisible to another connection. The duplicate scenario makes two logical deliveries; it is not proof that the backend naturally redelivers a crashed job.

### 6.4 Scenario API: transient failure and actual retry

```ruby
JobGuard.scenario(:retry_after_failure, adapter: :sidekiq)
  .job(ExportJob, export.id)
  .fault(:raise_once, checkpoint: :before_export_commit)
  .expect("final export record", equals: 1) {
    ExportResult.where(export_id: export.id).count
  }
  .run
```

A fixture or application test hook must call a named checkpoint for the fault to occur. The adapter must observe a real retry attempt according to the configured job policy; if the job has no automatic retry or the retry cannot occur within the scenario budget, return unsupported/inconclusive rather than pretending an application replay was a native retry. Use explicitly configured short retry delays in fixture jobs; never mutate global production retry configuration.

### 6.5 Scenario API: worker interruption (advanced)

```ruby
JobGuard.scenario(:worker_interrupt, adapter: :solid_queue)
  .job(ImportJob, import.id)
  .fault(:terminate_worker, checkpoint: :after_batch_commit)
  .expect("unique imported rows", equals: expected_rows) {
    ImportedRow.where(import_id: import.id).distinct.count(:external_id)
  }
  .run
```

Requires a dedicated owned worker, a durable checkpoint, opt-in interruption permissions and an explicit recovery policy. If the backend marks a job failed rather than retrying it, the scenario must either expect that outcome or execute a separately identified manual recovery step. Hard kill is a separate later scenario, not the default.

### 6.6 Proposed public objects

| Object | Responsibility |
|---|---|
| `JobGuard.configure` | Build and validate immutable configuration. |
| `JobGuard.scenario` | Start a scenario definition. |
| `ScenarioBuilder#job` | Register a job target and arguments. |
| `ScenarioBuilder#fault` | Register supported fault and checkpoint. |
| `ScenarioBuilder#expect` | Register a named probe and comparison. |
| `ScenarioBuilder#run` | Execute the validated scenario. |
| `Result#success?` | True only when required evidence and all assertions pass. |
| `Result#status` | Canonical outcome symbol. |
| `Result#to_h` | Versioned, sanitized result representation. |
| `JobGuard.checkpoint` | Explicit test-only worker-side instrumentation hook. |
| `JobGuard::Adapters` | Register adapters and query capabilities. |

Keep the first API small. Do not expose internal queue table structure or Redis keys as part of the stable contract.

### 6.7 CLI contract

| Command | Purpose |
|---|---|
| `jobguard doctor` | Validate test environment, dependencies, isolation, adapter and process support. |
| `jobguard capabilities --adapter sidekiq` | Show supported scenario types for the actual installed version/configuration. |
| `jobguard run --file PATH --adapter NAME` | Load trusted local Ruby scenario definitions and execute them. |
| `jobguard run ... --format json --output PATH` | Write a report without changing test semantics. |
| `jobguard compare --file PATH --adapters sidekiq,solid_queue` | Later: run each configuration in an isolated process. |

Exit codes: `0` all requested scenarios pass; `1` at least one invariant fails; `2` invalid config, unsupported required scenario, or infrastructure error; `3` timeout/inconclusive without a definite failure. If multiple results differ, use precedence 2 > 3 > 1 > 0 and preserve all individual results in the report. Document optional capability skips separately; strict CI is the default. A scenario file is executable Ruby supplied by the developer; never load untrusted remote files.

## 7. System architecture

### 7.1 Component diagram

```mermaid
flowchart TD
  A[Application test / RSpec / CLI] --> B[Scenario definition + configuration]
  B --> C[Preflight + capability validation]
  C --> D[Scenario orchestrator]
  D --> E[Adapter interface]
  D --> F[Fault controller / checkpoint coordinator]
  D --> G[Probe / invariant evaluator]
  D --> H[Owned resource supervisor]
  E --> I[Sidekiq adapter]
  E --> J[Solid Queue adapter]
  E -. later .-> K[GoodJob adapter]
  I --> L[(Isolated Redis)]
  J --> M[(Isolated SQL queue DB)]
  K --> N[(Isolated PostgreSQL)]
  H --> O[Dedicated worker process]
  L --> O
  M --> O
  N --> O
  O --> P[Durable test effects + event journal]
  F <--> P
  G --> P
  D --> Q[Result + reporters]
```

The runner and worker are distinct processes. They share only explicitly designated test infrastructure and a minimal test journal. The adapter chooses supported backend mechanisms; it must not depend on the scenario knowing backend internals. For the initial fixture implementation, the runner can own a local SQL event journal shared with the worker. Production applications may later supply an alternate probe/event sink, but this is not required for MVP.

### 7.2 Component responsibilities

| Component | Responsibilities | Must not do |
|---|---|---|
| Configuration | Parse, normalize, validate, freeze effective settings | Infer production endpoints or print secrets. |
| Scenario registry | Define required capabilities, steps and expected terminal evidence | Hide unsupported steps. |
| Orchestrator | Execute ordered steps, deadlines, evidence checks, error classification | Implement backend-specific retry logic. |
| Adapter | Enqueue, inspect public state, launch worker, expose capabilities | Claim delivery guarantees that the backend does not provide. |
| Resource supervisor | Own process groups, temp directories, service handles and cleanup | Kill arbitrary PIDs or remove unowned data. |
| Fault controller | Coordinate fixture checkpoints and opt-in test faults | Inject faults into unowned processes or live services. |
| Event journal | Persist run-correlated attempt, checkpoint and effect observations | Record raw job arguments or secret values by default. |
| Probe evaluator | Run user-supplied read-only observations and compare values | Assume all external effects can be counted automatically. |
| Reporter | Convert outcome/evidence into text, JSON and later JUnit | Convert missing evidence into success. |

### 7.3 Proposed adapter protocol

```ruby
module JobGuard
  module Adapters
    class Base
      def capabilities; raise NotImplementedError; end
      def preflight!(context); raise NotImplementedError; end
      def start_worker!(context); raise NotImplementedError; end
      def wait_ready!(worker, deadline:); raise NotImplementedError; end
      def enqueue!(job_spec, context); raise NotImplementedError; end
      def observe(handle, context); raise NotImplementedError; end
      def stop_worker!(worker, mode:, deadline:); raise NotImplementedError; end
      def cleanup!(context); raise NotImplementedError; end
    end
  end
end
```

This is an interface sketch, not a finished base class. Methods should return typed/value-object handles with ownership information. Capabilities are version/config-specific. Avoid the generic `retry!` in the base contract because native retry, Active Job retry and manual re-enqueue have different semantics. Optional capabilities may add explicit methods after contract review.

### 7.4 Run lifecycle

1. Assign a random run ID and record deterministic scenario seed where applicable.
2. Validate environment and ownership **before** writes or process launch.
3. Resolve adapter versions and capabilities.
4. Create isolated namespace, fixture data and event sink.
5. Boot the dedicated worker and wait for readiness with a monotonic deadline.
6. Execute scenario actions and observe correlated events.
7. Evaluate expected attempt counts, terminal state and application invariants.
8. Capture sanitized evidence, classify result, and clean up in an `ensure` path.
9. Record cleanup failures and upgrade the outcome to infrastructure error when necessary.
10. Write report atomically and return CLI/test-runner result.

A cleanup failure must never be masked by an earlier successful assertion. An interrupted runner can leave resources behind if it is forcibly killed; use an owned resource manifest and provide a narrowly scoped cleanup command later.

### 7.5 State model

```mermaid
stateDiagram-v2
  [*] --> Created
  Created --> Validated
  Validated --> Ready
  Ready --> Running
  Running --> Evaluating
  Evaluating --> Cleaning
  Created --> Cleaning: validation error
  Validated --> Cleaning: boot error
  Ready --> Cleaning: cancellation
  Running --> Cleaning: timeout/error
  Cleaning --> Passed
  Cleaning --> Failed
  Cleaning --> Inconclusive
  Cleaning --> Unsupported
  Cleaning --> InfrastructureError
  Passed --> [*]
  Failed --> [*]
  Inconclusive --> [*]
  Unsupported --> [*]
  InfrastructureError --> [*]
```

Only successful cleanup (or no allocated resources) permits a non-infrastructure outcome. Keep state transitions in a small auditable implementation with unit tests.

### 7.6 Correlation and durable evidence

- `run_id`: unique execution ID; `scenario_id`: stable scenario identifier; `logical_job_id`: business operation ID; `delivery_id`: queue handle when exposed; `attempt_id`: worker-generated event ID.
- Two enqueues may have different queue IDs while sharing a business idempotency key. An automatic retry may retain or change backend identifiers depending on implementation. Do not assume equivalence.
- Correlate via explicit fixture/test instrumentation and documented backend hooks. Never silently add unsupported arguments to an arbitrary job's `perform` method.
- Journal events: `worker_ready`, `enqueued`, `attempt_started`, `checkpoint_reached`, `fault_triggered`, `attempt_failed`, `attempt_finished`, `retry_observed`, `worker_stopped`, `probe_observed`, `cleanup_completed`.
- Use a separate committed event transaction/connection when an event must survive rollback. A crash can interrupt event writes; absent evidence remains unknown.
- Store UTC timestamps for reports, monotonic time for runner deadlines, and database event ordering for coordinated scenarios. Do not compare monotonic clocks across processes directly.

## 8. Execution model and scenario semantics

### 8.1 Three execution modes

| Mode | What executes | Claims allowed |
|---|---|---|
| Direct replay (optional fast helper) | Ruby method or explicitly inline adapter | Application logic under replay; not queue integration. |
| Real worker (default for reliability suite) | Actual backend queue and separate worker | Observed enqueue, delivery and application effects for that configuration. |
| Recovery experiment (advanced, opt-in) | Dedicated real worker with controlled interruption | Observed recovery or failure for that specific lifecycle and backend policy. |

The CLI and reports must include the mode. A direct replay result cannot satisfy the real-worker acceptance gate.

### 8.2 Scenario catalogue

| ID | Scenario | Procedure | Required evidence and expected assertions |
|---|---|---|---|
| S01 | Baseline delivery | Commit fixture, start worker, enqueue one job, wait for terminal result. | Matching worker-side attempt, completed business action, expected durable state. |
| S02 | Sequential duplicate replay | Submit same logical inputs twice, awaiting each attempt. | Two distinct deliveries/attempts; one or another explicitly expected business effect. |
| S03 | Transient exception and retry | Inject one exception before a named commit boundary; wait for configured automatic retry. | Failed first attempt, actual subsequent retry, final state invariant. |
| S04 | Concurrent duplicate replay | Enqueue duplicate logical jobs, synchronize two attempts at a test barrier. | Actual overlap proven by barrier events; unique accepted effect or other expected invariant. |
| S05 | Transaction commit | Enqueue within explicit transaction configured for deferred enqueue; commit and observe. | No premature worker-side effect under the declared policy; successful delivery after commit. |
| S06 | Transaction rollback | Enqueue within explicit transaction; roll back; observe bounded negative window. | No matching delivery/effect within the declared window, plus known queue/state evidence. No claim of eternal absence. |
| S07 | Graceful worker stop | Wait for named checkpoint, signal owned worker, observe shutdown and restart as required. | Verified signal/exit; backend-specific expected terminal or recovery state; invariant. |
| S08 | Hard worker kill | Kill dedicated worker after a durable checkpoint; restart fresh worker if needed. | Verified process exit, durable pre-kill event, observed backend outcome; loss/failure/unknown are permitted observations. |
| S09 | Retry exhaustion | Configure short bounded retry policy; always raise at named fault. | Correct number of observed attempts when verifiable, final failure evidence, no unintended effect. |
| S10 | Backend comparison | Run same fixture/expectations in independent backend boots. | Separate versioned results; explicit unsupported scenarios and differences. |
| S11 | Local dependency failure | Local fake HTTP service returns failure or controlled timeout, then succeeds. | Request/response attempts, retry evidence and accepted-effect counts. |

### 8.3 Outcome semantics

- `passed`: required scenario evidence exists, expected queue outcome is satisfied, every business assertion passes, and cleanup succeeds.
- `failed`: a required observation definitively violates the expected outcome or invariant, with enough evidence to make that judgment.
- `inconclusive`: timeout, missing attempt/checkpoint, or ambiguous state prevents determining the result; absence of evidence is not a pass.
- `unsupported`: capability or configuration is known not to support a requested scenario; detected as early as possible.
- `infrastructure_error`: setup, instrumentation, dependency, probe evaluation, process ownership, report writing or cleanup fails.

A backend failure may itself be the expected outcome in a failure-recovery experiment. Scenario results and job outcomes must be separate fields. Do not present a successful observation of job loss as proof that the job is reliable; the invariant and expectations should explain what was tested.

### 8.4 Fault injection policy

Faults are explicit, test-only and scoped to a run. A fault plan contains type, checkpoint, target run ID, optional attempt ordinal, deadline and expected acknowledgment. For a one-shot fault, consumption must be atomic across processes so that two workers cannot both claim it. Use a committed row or an equivalent atomic operation in owned infrastructure. Do not rely on an in-memory flag when the job runs in another process.

Initially implement `raise_once` in a sample fixture. Later add barrier and pause/release primitives. Process faults are introduced only after ownership tests and signal/teardown tests are complete. No monkey-patching arbitrary application code in the MVP. Do not use unbounded sleeps or global `Thread.kill` as reliability primitives.

### 8.5 Example fixture contract

The demo payment job should implement two variants:

- Unsafe variant: repeated requests to a fake payment endpoint create duplicate accepted effects. This must fail a one-charge invariant.
- Safe variant: use a stable application-defined idempotency key and a fake provider that atomically deduplicates accepted requests; record an application payment state. This must pass the same invariant.

The fake provider records both **request attempts** and **accepted charges**. These counts are intentionally distinct. Include a fixture where the provider accepts a charge but the job fails before updating local state. A real retry should preserve the idempotency key and reconcile the state. The fixture demonstrates a pattern, not production payment advice or a universal exactly-once guarantee.

## 9. Adapter specifications

### 9.1 Sidekiq OSS — first supported backend

**Requirements:** dedicated Redis instance, compatible Ruby/Rails/Sidekiq versions, external Sidekiq worker, test app configured for the actual Sidekiq adapter. Use the installed version's documented test API to ensure fake/inline modes are disabled; avoid relying on a single method across versions without compatibility tests.

- Queue prefix or unique queue per run; use a dedicated Redis service for isolation because named queues alone do not isolate global retry/scheduled/dead sets.
- Enqueue Active Job using the application's configured backend. Native `Sidekiq::Job` support is a separate tested path, not assumed from Active Job support.
- Launch worker via an argv array with explicit test environment, dedicated queues and known concurrency settings. Use public middleware/instrumentation hooks where documented [4][13].
- Collect attempts from the fixture journal; use public queue/job APIs for additional evidence where supported.
- Configure retries explicitly in fixtures. Avoid counting Active Job's retry and Sidekiq's backend retry as one mechanism; prevent unintended double layers in tests where the goal is a single policy.
- Graceful shutdown must follow documented backend lifecycle [6]. Hard kill can lose work under default OSS fetch semantics [5]; mark this as a possible outcome, not a test harness bug.
- Sidekiq Pro/Enterprise features are out of scope unless a licensed environment, separate capability flags and tests are available.

**Acceptance:** S01–S03 and unsafe-fixture detection against an actual external worker; real Redis isolation, versioned reports and teardown verified. S07–S09 added after MVP.

### 9.2 Solid Queue — second supported backend

**Requirements:** Rails/Active Job, Solid Queue configured as the actual backend, dedicated queue database and app database in the reference environment, external `bin/jobs` or documented equivalent process.

- Use PostgreSQL for the initial reference environment; SQLite support is optional and must have independent integration evidence.
- Bootstrap the queue schema using documented Rails/Solid Queue setup for the selected version, not hand-written copies of private queue tables.
- Prefer separate app and queue databases for the baseline. A same-database transaction experiment is a separately declared configuration, not implicitly equivalent.
- Start a dedicated worker/supervisor with a minimal test config, controlled poll intervals and no unrelated recurring jobs.
- Use documented job/worker interfaces and fixture evidence; avoid direct writes to internal execution tables.
- Active Job retry policies and Solid Queue failed-job recovery are separate. A process failure may mark work failed and not automatically retry [9]. Manual recovery, if requested and supported, must be labeled as such.
- Stop all owned child worker/dispatcher/supervisor processes; a parent exit alone does not prove teardown.

**Acceptance:** same core invariants as Sidekiq for S01–S03, plus explicit capability differences. S05–S08 require configuration-specific tests.

### 9.3 GoodJob — beta/stable extension

**Requirements:** PostgreSQL, GoodJob configured for external execution, separately launched documented worker, test adapter not overriding it [8].

- Reuse the adapter contract but implement GoodJob-specific readiness, execution and shutdown evidence.
- Document interrupted execution and configured retry behaviours; do not promise equivalent semantics to Sidekiq or Solid Queue.
- Disable unrelated scheduled work in fixtures. Account for database connection pool requirements.
- Add only if at least one independent user or maintainer validates the need and core adapters remain stable.

### 9.4 Capability matrix (target, not implementation status)

| Capability | Sidekiq OSS | Solid Queue | GoodJob |
|---|---|---|---|
| Real worker, sequential replay | MVP | MVP | Later |
| Controlled exception + configured retry | MVP | MVP | Later |
| Concurrent replay | Beta | Beta | Later |
| Transaction policy experiments | Config-dependent | Config-dependent | Config-dependent |
| Graceful interruption | Beta, policy-specific | Beta, policy-specific | Later |
| Automatic recovery after hard kill | Not guaranteed | Not guaranteed; failure/manual recovery possible | Config-dependent; verify empirically |
| Native job class support | Later separate path | Active Job | Active Job |
| Commercial extensions | Excluded | N/A | Excluded unless explicitly validated |

The runtime registry must describe actual implemented support and exact tested versions; the table above is a roadmap, not a statement of JobGuard's current capabilities.

## 10. Isolation, security and operational safety

### 10.1 Mandatory safeguards

1. Refuse Rails production/staging and unknown environment values. Require explicit test mode and a JobGuard opt-in marker.
2. Verify every queue and database target before the first write. Default to services provisioned by the project or an explicitly declared disposable test environment with ownership marker. Do not rely on database name suffixes alone.
3. No production secrets, API keys, or real customer data in fixture configurations. Local fake integrations are mandatory for payment/email/webhook examples.
4. Use per-run resources or isolated schema/database/queue identifiers. For MVP, serialize scenarios within a dedicated worker environment if parallel isolation has not been proven.
5. No `FLUSHALL`, broad queue deletion, arbitrary SQL truncation or unscoped process termination. Cleanup may remove only run-owned resources. Restrict any whole-service disposal to an instance created and owned by the test harness.
6. Spawn worker commands without shell interpolation; pass a fixed executable and argument vector. Validate user-configured paths and output destinations.
7. Capture process handles and groups created by the runner; verify ownership before signaling. Refuse to signal a PID supplied externally. Graceful stop first; hard kill only with explicit scenario permission and isolated process ownership.
8. Ensure deadlines on readiness, execution, retry observation and teardown. Bound child log size and temporary artifact size.
9. Disable outbound network access in the reference CI fixture where feasible, allowing only required local test services. Application code must be trusted and test-safe; JobGuard is not a sandbox for malicious Ruby.
10. Redact connection URLs, tokens, job arguments, emails, payment data and other sensitive values from reports by default. Diagnostic logs require explicit opt-in and still apply redaction.

### 10.2 Resource ownership and transaction visibility

- Maintain a run manifest of created resources with run ID, type, creation time and scoped teardown method.
- Worker processes need committed application records visible through independent database connections. Disable transactional fixtures only for the dedicated integration group, then clean only its data; do not change the entire application's test configuration.
- For a negative transaction test, use a bounded observation interval and durable queue evidence. Do not assert that an event can never occur based solely on a short wait.
- If ownership cannot be proven, stop and report a preflight error. Provide instructions to recreate a disposable environment instead of a force flag bypassing safety.

### 10.3 Threat and abuse model

| Threat | Mitigation / test |
|---|---|
| Accidental production connection | Reject non-test env, verify dedicated endpoints and resource markers, test refusal paths. |
| Destructive cleanup against shared infrastructure | Ownership manifest and scoped cleanup, sentinel regression tests. |
| Shell injection via argument/path | argv spawning and strict input validation. |
| Secret leakage through logs | Structured redaction tests and no raw payload reporting by default. |
| Untrusted scenario file | Only trusted local Ruby files; clearly documented execution risk. |
| Malicious HTML/JUnit content | Escape text; no unsanitized report interpolation. |
| Supply-chain compromise | Minimal dependencies, protected release workflow, security updates, trusted publishing. |
| Hanging or orphan worker | Monotonic deadlines, process-group ownership, teardown tests, documented recovery. |

## 11. Reporting and observability

### 11.1 Human output (illustrative)

```text
JobGuard 0.1.0 | Sidekiq OSS | real_worker
Scenario: duplicate_replay / PaymentJob
Run: example-001
  Delivery attempts observed: 2
  Accepted charges: expected 1, observed 2
  Worker cleanup: complete
FAIL: application invariant violated
Report: tmp/jobguard/example-001.json
```

### 11.2 JSON schema sketch

```json
{
  "schema_version": 1,
  "jobguard_version": "0.1.0",
  "run_id": "example-001",
  "scenario": "duplicate_replay",
  "mode": "real_worker",
  "adapter": {"name": "sidekiq", "version": "example", "edition": "oss"},
  "environment": {"ruby": "example", "rails": "example", "queue_store": "redis"},
  "status": "failed",
  "job_outcome": "completed",
  "duration_ms": 1275,
  "evidence": {"deliveries": 2, "attempts_observed": 2, "cleanup_complete": true},
  "assertions": [{"name": "accepted charges", "expected": 1, "actual": 2, "passed": false}],
  "limitations": ["Sequential replay is not native backend redelivery."],
  "errors": []
}
```

This is sample data, not a measured result. Add a checked-in JSON Schema, versioned fixtures and schema validation tests. Sanitize custom expected/actual values; permit safe scalars and explicitly redacted structured values. Never log full arguments by default. Include UTC start/end timestamps and seed in the implemented schema. Limit optional log excerpts and write reports atomically. JUnit later should map invariant failures to failures, infrastructure/inconclusive required scenarios to errors, and explicitly optional unsupported scenarios to skips. An HTML report is optional and must be offline, escaped and accessible.

### 11.3 Metrics for development

Collect local CI measures: scenario duration, boot overhead, teardown failures, unexpected timeouts, rerun frequency, capability coverage and fixture result accuracy. Publish aggregate benchmark methodology with environment and sample sizes. Do not add analytics tracking to the gem without a separate explicit opt-in design. Public adoption evidence can come from RubyGems downloads, public issues, pilot feedback with permission and downstream usage; downloads/stars are not equivalent to active users.

## 12. Repository and technical stack

### 12.1 Proposed stack

| Area | Choice | Reason |
|---|---|---|
| Core | Ruby, Bundler, RubyGems | Native ecosystem and distributable library. |
| Application integration | Rails Active Job | Shared public job abstraction. |
| Queue services | Sidekiq OSS + Redis; Solid Queue + PostgreSQL; later GoodJob | Practical backends with different semantics. |
| Tests | RSpec, later Minitest integration | Familiar developer interfaces; test the core independently. |
| Style | RuboCop or Standard Ruby (choose one) | Consistent, low-friction style. |
| Infrastructure | Docker Compose for sample and CI services; no Docker runtime dependency in gem | Reproducible local setup. |
| CI | GitHub Actions, ruby/setup-ruby, dependency lockfiles for fixtures | Automated matrix and release gates. |
| Docs | Markdown README + docs/; YARD when helpful | Low maintenance, searchable docs. |
| License | MIT (proposed) | Permissive reuse; verify dependency obligations. |

Use maintained dependencies, minimize runtime dependencies, and load adapters lazily. Set an initial target Ruby 3.3/3.4 and Rails 8.0/8.1 **only after checking currently supported versions and backend dependency constraints**. Pin a known-good combination in example lockfiles; expand the supported version matrix only after CI passes. Do not declare compatibility with untested versions. Linux is the reference platform for real-worker/fault tests; macOS requires validation, and Windows process fault support is deferred.

### 12.2 Repository structure

```text
jobguard/
├── README.md
├── LICENSE.txt
├── CHANGELOG.md
├── CONTRIBUTING.md
├── CODE_OF_CONDUCT.md
├── SECURITY.md
├── AI_USAGE.md
├── ROADMAP.md
├── Gemfile
├── jobguard.gemspec
├── Rakefile
├── .rubocop.yml
├── exe/jobguard
├── lib/
│   ├── jobguard.rb
│   └── jobguard/
│       ├── version.rb
│       ├── configuration.rb
│       ├── errors.rb
│       ├── scenario_builder.rb
│       ├── runner.rb
│       ├── result.rb
│       ├── capabilities.rb
│       ├── adapters/
│       │   ├── base.rb
│       │   ├── sidekiq.rb
│       │   └── solid_queue.rb
│       ├── scenarios/
│       │   ├── baseline.rb
│       │   ├── duplicate_replay.rb
│       │   └── retry_after_failure.rb
│       ├── infrastructure/
│       │   ├── preflight.rb
│       │   ├── resource_manifest.rb
│       │   ├── worker_supervisor.rb
│       │   └── event_journal.rb
│       ├── faults/
│       │   ├── plan.rb
│       │   └── checkpoint.rb
│       ├── assertions/
│       │   └── probe.rb
│       ├── reporters/
│       │   ├── text.rb
│       │   └── json.rb
│       └── integrations/
│           └── rspec.rb
├── spec/
│   ├── unit/
│   ├── contract/
│   ├── integration/
│   ├── acceptance/
│   └── support/
├── examples/
│   └── rails_demo/             # dedicated app + fixture worker + fake service
├── schemas/result-v1.json
├── docs/
│   ├── quickstart.md
│   ├── architecture.md
│   ├── safety.md
│   ├── scenario-catalogue.md
│   ├── adapter-support.md
│   ├── troubleshooting.md
│   └── decisions/
├── compose.yml
└── .github/
    ├── workflows/ci.yml
    ├── workflows/release.yml
    ├── ISSUE_TEMPLATE/
    └── pull_request_template.md
```

This is the proposed tree. Avoid empty abstractions: create files only as functionality lands. Keep backend fixtures and their dependencies outside core runtime requirements.

## 13. Testing and quality requirements

### 13.1 Test layers

| Layer | Coverage |
|---|---|
| Unit | Config validation, scenario builder, capabilities, state transitions, deadlines, probe comparators, redaction, status/exit mapping, result serialization. |
| Adapter contract | Start/ready/enqueue/observe/stop/cleanup, capability negotiation, missing dependencies, invalid config, owned resource enforcement. |
| Integration | Actual Redis/Sidekiq and SQL/Solid Queue worker processes, committed fixtures, baseline/replay/retry, teardown. |
| Acceptance | Install the built gem in a clean sample app, execute CLI/RSpec quickstart, verify expected outcomes for safe and unsafe jobs. |
| Safety regression | Unsafe environment, shared resource sentinel, fake adapter detection, process ownership refusal, malformed inputs, secret redaction, timeout/exception cleanup. |
| Compatibility | Published Ruby/Rails/backend matrix; at least one stable pinned reference combination per adapter and relevant lower/upper supported boundaries. |
| Performance | 30 repeated core runs; report cold/warm boot time, scenario latency, cleanup time and unexplained flakes. |

### 13.2 Minimum mandatory test cases

- [ ] Non-test environment rejected before any queue/database write.
- [ ] Unowned infrastructure or unsafe endpoint refused even with a test-like database name.
- [ ] Invalid job type, arguments and unsupported scenario produce useful errors.
- [ ] Worker readiness timeout results in infrastructure error and cleanup.
- [ ] Fake/inline queue mode cannot produce a passing real-worker result.
- [ ] Baseline job completes with correlated worker event and correct durable effect.
- [ ] Two deliveries with same logical ID are both observed; duplicate effect is detected.
- [ ] Idempotent fixture passes; unsafe fixture fails with identical assertion definition.
- [ ] One-shot injected failure is observed and consumed atomically.
- [ ] Native retry evidence is distinguished from manual re-enqueue.
- [ ] No retry / missing retry evidence does not pass a retry scenario.
- [ ] Probe exception is an infrastructure error, not an application invariant failure.
- [ ] Timeout or missing checkpoint returns inconclusive, not a pass.
- [ ] Parallel/sequential runs cannot observe another run's journal or effects.
- [ ] Unrelated sentinel queue/db records survive cleanup.
- [ ] Runner exception tears down every owned child process.
- [ ] Cleanup failure is visible even when an invariant passed.
- [ ] JSON matches schema; secrets never appear in default output or errors.
- [ ] CLI exit codes and RSpec result mapping agree.
- [ ] Built gem installs in a clean bundle and example commands execute as documented.

Later tests add concurrent overlap verification, rollback isolation, graceful stop, hard-kill ownership checks, recovery policies, Minitest/JUnit and GoodJob contracts.

### 13.3 CI design

- Fast PR gate: style, unit tests, schema validation, gem build and one real-worker smoke test per MVP adapter.
- Full PR/nightly matrix: supported version combinations, fault/safety suites, repeatability and teardown checks. Avoid Cartesian explosion by using explicit supported tuples.
- Service containers: isolated PostgreSQL and Redis per job or worker suite; no shared external services or production credentials.
- Use timeouts for the workflow and each integration scenario. Archive only sanitized reports and logs with bounded retention.
- Run external contributor PRs with minimal read-only permissions. Publishing jobs must not execute untrusted PR code with release credentials.
- Track flakiness honestly. No blanket retries of failed tests to hide timing problems. A known flaky test needs a tracked issue, owner and fix; it must not be relied upon as release evidence.
- Measure coverage (proposed core line coverage target ≥ 90%, branch focus on safety and outcome paths), but do not substitute coverage percentage for scenario validity.

## 14. Implementation roadmap and backlog

Estimates assume one developer learning Ruby while building the project. Plan for 12–16 part-time weeks, with scope reductions if integration or user validation takes longer. A one- to two-week prototype is possible but is not a production-ready release. All tasks below are proposed GitHub issues; their IDs are planning identifiers, not existing issue numbers.

| Milestone | Target | Work packages | Exit gate |
|---|---|---|---|
| M0 — Discovery | Week 1 | JG-01–04 | Documented need, competitive review, at least two prospective pilot users or an explicit pivot decision. |
| M1 — Foundation | Weeks 2–3 | JG-05–10 | Core unit tests, safe configuration, gem builds, local service fixture. |
| M2 — Sidekiq vertical slice | Weeks 4–5 | JG-11–15 | Real worker baseline, replay and retry; safe vs unsafe fixture results. |
| M3 — Solid Queue and alpha | Weeks 6–7 | JG-16–20 | Second adapter passes contracts; CLI, reports, quickstart and 0.1 release. |
| M4 — Advanced reliability | Weeks 8–10 | JG-21–25 | Concurrent replay, transaction scenarios and safe graceful stop. |
| M5 — Pilot and hardening | Weeks 11–12 | JG-26–30 | Independent pilot feedback, repeatability, safety and CI checks. |
| M6 — Stable candidate | Weeks 13–16 | JG-31–36 | Minitest, comparison, conditional GoodJob support, docs and release readiness review. |

### Detailed issue backlog

| ID | Issue title | Dependencies | Definition of done |
|---|---|---|---|
| JG-01 | Interview Ruby/Rails developers | None | Five conversations attempted; summarize actual responses and unresolved demand. |
| JG-02 | Audit existing gems and upstream issues | None | Comparison with links and capability gaps; upstream-first decision recorded. |
| JG-03 | Validate name, license and supported versions | None | Namespace availability, license/dependency compatibility and reference version tuples checked. |
| JG-04 | Write design RFC and scope decision | 01–03 | Public RFC or feedback thread with clear MVP and non-goals. |
| JG-05 | Scaffold gem and CI | 03 | Clean checkout runs unit tests, lint, gem build. |
| JG-06 | Implement configuration and errors | 05 | Validated immutable config; safety defaults and errors tested. |
| JG-07 | Implement ownership and preflight | 06 | Reject unsafe targets before writes; sentinel tests pass. |
| JG-08 | Build run lifecycle and deadlines | 06 | State transitions, cancellation and bounded waits tested. |
| JG-09 | Build owned worker supervisor | 07,08 | Process readiness, stop and exception cleanup tests. |
| JG-10 | Build example app and durable event journal | 07 | Committed fixtures, isolated services, journal correlation tests. |
| JG-11 | Implement adapter contract | 08–10 | Shared contract suite and capabilities API. |
| JG-12 | Implement Sidekiq actual enqueue/worker | 11 | Baseline observed in real Redis and worker. |
| JG-13 | Implement replay scenario and probes | 12 | Safe and unsafe payment fixtures distinguished. |
| JG-14 | Implement controlled failure and retry | 12,13 | Automatic retry evidence and no-retry negative case. |
| JG-15 | Add RSpec integration | 13,14 | Status-to-test result mapping and example tests. |
| JG-16 | Implement Solid Queue fixture and adapter | 11,13 | External worker, queue schema, ownership and baseline. |
| JG-17 | Validate Solid Queue replay and retry | 14,16 | Core scenarios pass; differences documented. |
| JG-18 | Implement result, JSON schema and CLI | 13 | Valid report, strict exit codes, doctor and capabilities. |
| JG-19 | Write quickstart and troubleshooting | 15–18 | Independent developer attempts clean installation. |
| JG-20 | Publish alpha | 17–19 | Tagged gem, changelog, actual support matrix, known limitations. |
| JG-21 | Implement atomic concurrent barrier | 14 | Verified overlap; missed overlap inconclusive. |
| JG-22 | Add concurrent replay fixture | 21 | Race-sensitive fixture fails; correct fixture passes. |
| JG-23 | Implement transaction scenarios | 17 | Commit/rollback under documented topology and policy. |
| JG-24 | Implement graceful interruption | 09,17 | Owned process stop and backend-specific evidence. |
| JG-25 | Hard-kill feasibility spike | 24 | Document observed outcomes and decide whether to ship. |
| JG-26 | Extend isolation and cleanup regressions | 17,24 | Cross-run tests and unrelated sentinel preservation. |
| JG-27 | Implement report redaction and JUnit | 18 | Secret/escaping/schema regression tests. |
| JG-28 | Expand version matrix and repeatability | 17,26 | Publish tested combinations and actual benchmark results. |
| JG-29 | Conduct external pilot sessions | 20 | Feedback and reproducible reports from willing users. |
| JG-30 | Resolve pilot blockers and release beta | 26–29 | Document known issues; avoid claiming untested capability. |
| JG-31 | Add Minitest integration | 15,18 | Equivalent failure semantics to RSpec. |
| JG-32 | Add isolated backend comparison | 17,18 | Independent boots with explicit differences and unsupported cases. |
| JG-33 | GoodJob adapter spike | 11,29 | User demand and feasibility confirmed, or defer with rationale. |
| JG-34 | Implement and test GoodJob if approved | 33 | Contract and actual external worker suite passes. |
| JG-35 | Complete public docs and security process | 30–34 | Versioned support, contributor docs, security disclosure route. |
| JG-36 | Stable release review | 28–35 | Acceptance checklist signed off; release or defer with blockers. |

### Suggested first seven days

| Day | Work | Evidence to produce |
|---|---|---|
| 1 | Read upstream documentation, learn Ruby/Bundler basics, validate package name | Research notes and dependency/version decisions. |
| 2 | Discuss the problem with queue maintainers and Rails developers | Feedback links or dated notes; no invented endorsements. |
| 3 | Scaffold gem, create demo Rails app, bring up disposable Redis and PostgreSQL | Clean local setup, first CI workflow. |
| 4 | Implement configuration, environment and ownership validation | Tests rejecting unsafe configuration. |
| 5 | Boot a real Sidekiq worker and capture a correlated job attempt | Repeatable baseline integration test. |
| 6 | Implement duplicate replay and accepted-effect probe | Safe vs unsafe fixture evidence. |
| 7 | Write prototype README and demo; share with interested developers | Public prototype (if ready), feedback and next issue list. |

Do not publish incomplete claims to meet the December 31 grant deadline. If pursuing the current fellowship, use a distinct existing-project proposal supported by maintainers and only promise feasible upstream deliverables.

## 15. Final deliverables and acceptance checklist

### 15.1 MVP deliverables (0.1)

| ID | Deliverable | Verification |
|---|---|---|
| D01 | Public Ruby repository with MIT license and gemspec | Clean clone, documented ownership, valid gem build. |
| D02 | Core scenario runner and safety preflight | Unit + safety regression tests; refusal before unsafe writes. |
| D03 | Sidekiq OSS adapter | Actual external worker integration suite with Redis. |
| D04 | Solid Queue adapter | Actual worker integration suite with dedicated PostgreSQL; defer explicitly if unavailable. |
| D05 | Baseline, duplicate replay and real configured retry scenarios | Required evidence and known-good/known-bad fixtures. |
| D06 | RSpec integration and CLI | Clean example app uses both; exit semantics verified. |
| D07 | Human-readable and JSON reports | Schema tests, outcome classification and redaction. |
| D08 | Reproducible demo app and local fake payment service/ledger | Documented setup and expected result for each fixture. |
| D09 | Automated CI and support matrix | Public passing workflow on each declared tuple. |
| D10 | README, quickstart, scenario reference, safety and troubleshooting docs | Independent onboarding trial; docs match released capabilities. |
| D11 | Versioned alpha package and release notes | Install from RubyGems or approved registry after name/ownership checks. |

### 15.2 Stable release deliverables (1.0 target)

- D12: Concurrent replay and explicit transaction-policy scenarios, with independent connection and overlap evidence.
- D13: Graceful shutdown experiments and, only if safe and validated, optional hard-kill observations with backend-specific outcomes.
- D14: Minitest integration, JUnit report and CI example.
- D15: Cross-adapter comparison with isolated boots and capability reporting.
- D16: GoodJob adapter, conditional on demand and passing contract tests; otherwise document deferral.
- D17: Repeatability/benchmark report, support policy, compatibility matrix and migration recipes.
- D18: Contributor guide, adapter author guide, security policy, changelog, release workflow and maintenance roadmap.
- D19: Pilot feedback and documented changes made in response; no fabricated adoption metrics.
- D20: Stable tagged release and a final engineering report linking issues, PRs, tests, package releases and known limitations.

### 15.3 Definition of done for every pull request

- [ ] Linked issue and a clear problem statement.
- [ ] Implementation matches documented scope and public interfaces.
- [ ] Positive, negative and relevant safety tests added or updated.
- [ ] Tests and lint pass locally and in CI; real-worker claims have integration evidence.
- [ ] Errors, configuration, security implications and limitations documented.
- [ ] No secrets, personal data, production endpoints, or unreviewed copied code.
- [ ] AI-assisted work disclosed accurately where required; author can explain every submitted change.
- [ ] Changelog/API compatibility considered; reviewer feedback addressed.

### 15.4 Release go/no-go checklist

- [ ] All mandatory scenarios pass with safe fixtures and fail appropriately with broken fixtures.
- [ ] No unsupported capability is advertised as supported.
- [ ] Safety and teardown regressions pass; no unresolved critical security issues.
- [ ] Report schema and exit codes stable and tested.
- [ ] Clean-install acceptance suite passes using built package.
- [ ] Compatibility table matches actual CI outcomes.
- [ ] Repeatability runs meet the documented target or unresolved failures block release.
- [ ] Quickstart independently tested; limitations and migration notes included.
- [ ] Maintainer can reproduce the release from a clean checkout.
- [ ] Release artifact, tag and changelog linked; feedback/support channel available.

## 16. Release, documentation and maintenance

### 16.1 Release process

1. Validate name availability and publisher identity. Configure MFA and, where supported, RubyGems trusted publishing [14][15].
2. Select supported dependency ranges based on actual CI evidence. Package only intended source/docs; exclude local secrets and artifacts.
3. Update version, changelog, compatibility table and known limitations.
4. Build the gem and test installation in a fresh example app. Inspect packaged files and verify the artifact checksum.
5. Run required CI and safety suites against the release commit; review dependency/security findings.
6. Tag release, publish via protected workflow, and verify package availability and install instructions. Do not publish from an untrusted PR workflow.
7. Announce with an actual demo and limitations. Monitor feedback and issue reports.

Use semantic versioning: 0.x is experimental; after 1.0, breaking public API changes require a major version and migration guide. Define a documented support window based on maintainer capacity and supported upstream versions.

### 16.2 Documentation deliverables

| Document | Required content |
|---|---|
| README | Problem, fit, what is not covered, installation, minimal example, actual adapters, links. |
| Quickstart | From blank checkout through local services and first result, cleanup instructions. |
| Scenario catalogue | Preconditions, required evidence, interpretation, supported versions and examples. |
| Safety guide | Environment isolation, database visibility, ownership, fake external integrations and faults. |
| Adapter guide | Capability protocol, contract suite and new adapter review checklist. |
| Troubleshooting | Fake-mode detection, missing data, retry timeouts, service boot, teardown failure. |
| Migration guide | Comparing queues, transaction-policy differences, what reports cannot prove. |
| Security policy | Supported versions, reporting route, responsible handling of vulnerabilities. |
| Contributor guide | Setup, test commands, coding standards, review process and disclosure expectations. |

### 16.3 Maintenance and governance

- Use public issues, a roadmap and labeled reproducible bug reports. Avoid automatically closing useful issue reports just because they are old.
- Start with one maintainer and invite trusted contributors after real contributions. Document review and release permissions.
- Triage bugs/security reports consistently within actual capacity; do not promise an SLA the project cannot sustain.
- Review dependency updates and compatibility regularly. Keep optional integrations isolated to avoid excessive maintenance cost.
- Publish periodic summaries with changes, unresolved issues and real usage signals.
- Include `AI_USAGE.md` describing disclosure process and human review. AI-assisted planning and implementation, if used, must be declared accurately. Do not describe generated code as human-written or conceal its provenance. A grant's AI-use rules override project defaults.

## 17. Community validation and adoption

### 17.1 Discovery questions

Ask developers about actual workflow rather than whether they like the idea:

- Which queues do you use and how do you test jobs in CI today?
- What bug involving retries, duplicate effects, transactions or worker interruption escaped your tests?
- Have you tried a real worker in a test suite? What setup or flakiness issues prevented adoption?
- What is the minimum helper or fixture that would be useful enough to add to your Gemfile?
- Which existing tools already cover the problem? Would an upstream feature be preferable to a new dependency?
- Would you test a small prototype on a non-production project and share feedback?

### 17.2 Validation and launch plan

| Stage | Action | Exit signal |
|---|---|---|
| Discovery | Discuss with queue maintainers, Rails developers and platform engineers; review existing solutions. | Repeated concrete pain point and at least two willing trial users, or change scope. |
| Prototype | Share a minimal reproducible duplicate/retry demo and clear limitations. | One external user can reproduce the example. |
| Pilot | Invite independent projects to try on safe test environments; log setup barriers and requests. | Real feedback and fixes; no pressure to grant stars. |
| Release | Publish gem, docs, example repo and a technical article demonstrating a real scenario. | Installable release and actionable issues. |
| Growth | Seek upstream docs links, conference/blog demonstrations, community discussions where welcome. | Evidence of repeat usage, external issues/contributions or downstream dependencies. |

Respect community norms. Don't spam issue trackers with grant requests; contact the relevant maintainers on their preferred channels. Don't treat the existence of an open issue as permission to own it. Avoid buying stars, manufacturing downloads, or promising users funding for endorsements.

### 17.3 Adoption metrics (track, not fabricate)

Record weekly: RubyGems downloads (with caveats), unique independent trial projects, documented downstream use, external issues/PRs, successful onboarding attempts, integration failures and resolved feedback. Maintain a public release history. Obtain consent before identifying pilot teams publicly. Targets are aspirational and should be revised based on real demand.

## 18. Funding plan and grant deliverables

### 18.1 Current Gem Fellowship eligibility

The official fellowship page [16] says it supports existing projects rather than funding new ones from scratch. The 2027 announcement [17] prioritizes established projects with meaningful user bases. The FAQ provides a path to propose work on another project when the maintainers are willing to accept or mentor the work. The application form requires disclosure of AI usage and payment after work is verified. Check the exact rules, deadline and payment arrangements before submission; grant cycles and eligibility may change.

**Immediate 2027 option:** Contact existing Sidekiq testing, Solid Queue or other Ruby project maintainers, ask what reliability-testing improvement they would welcome, and agree on a scoped upstream contribution. A proposal might deliver real-worker testing recipes, minimal helper APIs, regression fixtures and documentation. Get written maintainer support and cite it. Do not imply JobGuard already has a user base or submit a greenfield roadmap as existing maintenance.

**Future own-project option:** Build and release JobGuard, obtain independent usage and feedback, and apply in a future eligible funding cycle if available. Ask for improvement/maintenance of the existing released project, not financing its creation. Do not assume the fellowship will run again or select this project.

### 18.2 Illustrative future grant scope (only after adoption)

Proposed amount: **$5,000 USD** for a 10–12 week maintenance/improvement phase. This is a planning example, not an approved award or an estimate of acceptance probability. Replace deliverables with actual backlog items, adopter requests and remaining scope at application time.

| Work package | Proposed allocation | Evidence of completion |
|---|---:|---|
| Harden existing adapters and worker lifecycle | $1,500 | Linked issues/PRs, actual integration tests, release notes. |
| Add concurrency and interruption scenarios | $1,250 | Known-good/known-bad fixtures, documented capability differences. |
| Compatibility, repeatability and safety CI | $1,000 | Tested version matrix, regression runs, sanitized reports. |
| Documentation and independent pilot support | $750 | Quickstart, recipes, anonymized/consented feedback and fixes. |
| Release, final report and maintenance planning | $500 | Published package, changelog, deliverable-to-PR mapping. |
| **Total** | **$5,000** | Verified deliverables. |

Payment and tax treatment depend on the grant terms and local rules. Confirm whether an invoice and international bank transfer can be arranged, and account for any local taxes; do not represent payment capability as confirmed unless it is. Because payment may follow completion, plan for unfunded development and infrastructure costs until verification.

### 18.3 Grant evidence checklist

- [ ] Existing project URL, published release(s), license and public contribution history.
- [ ] Actual problem evidence and independent user/maintainer feedback.
- [ ] Specific linked issues or milestone with measurable acceptance criteria.
- [ ] Evidence of maintainer support when contributing to another project.
- [ ] Feasible timeline, amount, deliverable breakdown and verification method.
- [ ] Accurate description of current project maturity; no invented users, downloads or PRs.
- [ ] Explicit AI disclosure covering actual planning, writing and coding assistance.
- [ ] Payment, invoicing and tax responsibilities understood.

### 18.4 Suggested AI disclosure (adapt to actual usage)

This specification was generated with AI assistance and reviewed sources. It is not a record of work completed. If used in a grant application, disclose the assistance. A possible factual disclosure, after checking it matches actual use:

> I used ChatGPT to research the ecosystem, identify possible project requirements and draft a planning specification. I will validate the proposed design against upstream documentation, implement and review contributions with human understanding, and disclose additional AI-assisted work accurately. No project adoption, completed feature or maintainer endorsement is claimed unless it can be verified.

Do not use this disclosure as permission to submit unreviewed or vibecoded work. The programme's rules govern eligibility.

## 19. Risks, decisions and open questions

| Risk | Impact | Mitigation | Trigger to reconsider |
|---|---|---|---|
| Existing gem already solves the core need | High | Competitor review and interviews before broad implementation | Comparable maintained tool satisfies target users; contribute upstream instead. |
| Ruby learning curve | Medium | Build one end-to-end slice and read source/tests before adding abstractions | Cannot explain or maintain integration code. |
| Divergent backend semantics | High | Capability registry, scenario-specific evidence and documented limits | Shared API starts masking backend guarantees. |
| Flaky real-worker tests | High | Durable barriers, monotonic deadlines, pinned fixtures and repetition tests | Unexplained flakes block release. |
| Unsafe resource cleanup | Critical | Dedicated ownership, sentinel regression tests and explicit fault opt-in | Any potential production impact blocks distribution. |
| Private API changes | High | Public hooks/interfaces, version constraints and contract tests | Adapter requires undocumented writes or fragile monkey patches. |
| Low adoption | High | Focus on core pain point, pilot before expanding | No independent users after outreach; narrow or pivot. |
| Scope creep (UI, AI, many adapters) | Medium | No hosted dashboard; phase gates and explicit non-goals | MVP delayed by nonessential features. |
| Funding not awarded | High | Treat grant as optional, maintain a small sustainable core | Project depends on unconfirmed funding. |
| AI policy violation | High | Honest disclosure, human review and test evidence | Work cannot be explained or provenance is unclear. |

### Open architecture decisions to record as ADRs

- ADR-001: Package name, license and ownership.
- ADR-002: Initial Ruby/Rails/backend version tuples and support window.
- ADR-003: Journal transport and explicit test instrumentation strategy.
- ADR-004: Isolation model: owned service per run vs isolated fixture suite.
- ADR-005: Adapter API and capability detection without private backend writes.
- ADR-006: How to distinguish native backend retries, Active Job retries and manual replay.
- ADR-007: Concurrency checkpoint and barrier design.
- ADR-008: Signal ownership, platform support and whether hard-kill experiments are safe to release.
- ADR-009: Result schema compatibility and status precedence.
- ADR-010: Whether GoodJob support is justified by actual user demand.

### Final decision rule

Build the smallest usable real-worker reliability test first. Expand only when the core scenarios demonstrate correctness, safety and independent demand. The project's value is measured by the defects developers can reproduce and prevent, not the number of adapters, GitHub stars or grant dollars requested.

## 20. References

Official documentation and primary community evidence used for technical and funding decisions (reviewed for this specification on 24 December 2026; re-check mutable pages and exact version-specific APIs before implementation). The linked issue demonstrates a reported need, not necessarily an open or unassigned task.

1. [Solid Queue #711 — real-adapter test support][1]
2. [Rails — Testing Rails Applications][2]
3. [Rails — Active Job Basics][3]
4. [Sidekiq — Testing][4]
5. [Sidekiq — Reliability][5]
6. [Sidekiq — Deployment][6]
7. [GitLab — Sidekiq idempotent jobs][7]
8. [GoodJob repository and documentation][8]
9. [Solid Queue repository and documentation][9]
10. [RSpec Sidekiq repository][10]
11. [Mission Control Jobs repository][11] — additional competitor to validate.
12. [Shopify Job Iteration repository][12] — additional related tool to validate.
13. [Sidekiq — Middleware][13]
14. [RubyGems — Make your own gem][14]
15. [RubyGems — Trusted publishing][15]
16. [Gem Fellowship — official programme and FAQ][16]
17. [Mike Perham — 2027 Gem Fellowship announcement][17]

[1]: https://github.com/rails/solid_queue/issues/711
[2]: https://guides.rubyonrails.org/testing.html
[3]: https://guides.rubyonrails.org/active_job_basics.html
[4]: https://github.com/sidekiq/sidekiq/wiki/Testing
[5]: https://github.com/sidekiq/sidekiq/wiki/Reliability
[6]: https://github.com/sidekiq/sidekiq/wiki/Deployment
[7]: https://docs.gitlab.com/development/sidekiq/idempotent_jobs/
[8]: https://github.com/bensheldon/good_job
[9]: https://github.com/rails/solid_queue
[10]: https://github.com/wspurgin/rspec-sidekiq
[11]: https://github.com/rails/mission_control-jobs
[12]: https://github.com/Shopify/job-iteration
[13]: https://github.com/sidekiq/sidekiq/wiki/middleware
[14]: https://guides.rubygems.org/make-your-own-gem/
[15]: https://guides.rubygems.org/trusted-publishing/
[16]: https://gem.coop/fellowship/
[17]: https://www.mikeperham.com/2026/12/03/2027-gem-fellowship-applications-are-open/
