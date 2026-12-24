# Repeatability and timing

Measured on 24 December 2026 with `bundle exec rake benchmark RUNS=30`.

**450 scenarios, 0 unexpected results.** Each of 30 rounds per backend ran three safe scenarios that must pass and two unsafe ones that must fail. Nothing was retried or left out. The rounds were repeated later that day, after a round of fixes, with the same result: 450 scenarios, 0 unexpected. They were repeated once more on 25 December 2026, after the features that came later: 450 scenarios, 0 unexpected. The timings below are from the first measurement, because the later ones ran several backends at the same time on a busy machine. A direct comparison of the code before and after those features showed the same medians: 3.5 s for Sidekiq, 2.2 s for Solid Queue and 2.8 s for GoodJob.

## Timing

Seconds, as median / 95th percentile over 30 samples per row.

| Backend | Scenario | Worker boot | Enqueue to first attempt | Stop and clean up | Total | Longest |
|---|---|---|---|---|---|---|
| Sidekiq 8.1.8 | safe baseline | 0.9 / 2.0 | 0.2 / 0.4 | 2.1 / 2.6 | 3.8 / 5.2 | 7.0 |
| Sidekiq 8.1.8 | safe duplicate replay | 0.8 / 1.9 | 0.2 / 0.4 | 2.1 / 2.1 | 3.5 / 5.1 | 7.4 |
| Sidekiq 8.1.8 | safe retry after failure | 0.8 / 1.8 | 0.2 / 0.4 | 2.6 / 2.6 | 6.5 / 8.5 | 10.7 |
| Sidekiq 8.1.8 | unsafe duplicate replay | 1.0 / 2.3 | 0.2 / 0.4 | 2.1 / 2.6 | 4.0 / 6.2 | 6.4 |
| Sidekiq 8.1.8 | unsafe retry after failure | 0.8 / 2.4 | 0.2 / 0.4 | 2.5 / 2.6 | 6.6 / 9.1 | 10.0 |
| Solid Queue 1.7.2 | safe baseline | 1.1 / 1.6 | 0.2 / 0.2 | 0.2 / 0.3 | 1.9 / 2.6 | 3.1 |
| Solid Queue 1.7.2 | safe duplicate replay | 1.1 / 1.2 | 0.2 / 0.2 | 0.2 / 0.3 | 2.0 / 2.2 | 2.6 |
| Solid Queue 1.7.2 | safe retry after failure | 1.1 / 1.4 | 0.2 / 0.3 | 0.2 / 0.2 | 3.0 / 3.3 | 4.1 |
| Solid Queue 1.7.2 | unsafe duplicate replay | 1.1 / 1.2 | 0.2 / 0.2 | 0.2 / 0.3 | 2.0 / 2.2 | 3.2 |
| Solid Queue 1.7.2 | unsafe retry after failure | 1.1 / 1.2 | 0.2 / 0.3 | 0.2 / 0.3 | 3.0 / 3.2 | 3.6 |
| GoodJob 4.24.3 | safe baseline | 0.8 / 1.0 | 0.4 / 0.8 | 0.8 / 0.9 | 2.3 / 2.8 | 3.0 |
| GoodJob 4.24.3 | safe duplicate replay | 0.8 / 1.0 | 0.4 / 0.5 | 1.0 / 1.1 | 2.6 / 2.9 | 3.3 |
| GoodJob 4.24.3 | safe retry after failure | 0.8 / 1.1 | 0.4 / 0.7 | 0.9 / 1.0 | 3.4 / 4.0 | 4.5 |
| GoodJob 4.24.3 | unsafe duplicate replay | 0.8 / 1.0 | 0.4 / 0.5 | 1.0 / 1.1 | 2.6 / 2.8 | 3.3 |
| GoodJob 4.24.3 | unsafe retry after failure | 0.8 / 1.1 | 0.4 / 0.7 | 1.0 / 1.0 | 3.4 / 4.1 | 4.1 |

"Worker boot" runs from the start of the scenario until the worker is ready, so it includes the preflight checks. Loading your application in the runner comes on top, once per command.

| Backend | First worker boot | Median worker boot |
|---|---|---|
| Sidekiq 8.1.8 | 1.3 | 0.9 |
| Solid Queue 1.7.2 | 2.3 | 1.1 |
| GoodJob 4.24.3 | 0.8 | 0.8 |

Every worker is a new process, so there is no real warm start. The first boot is listed to show what caching by the operating system changes.

## Reading the numbers

- The retry scenarios include a one second retry delay in the job, plus the time the backend's scheduler needs to notice it.
- Sidekiq's scheduler sleeps for a random time, which explains most of the spread in its retry scenario.
- A larger application takes longer to boot. Boot time is the part that will grow most for you.

## Large runs

Measured on the same machine with generated data. Polling a journal of 5,000 events 200 times takes about 0.05 s. For 1,000 results with 150 events each (29 MB) the JSON report takes 2.1 s, the HTML report 2.3 s, and comparing two such reports less than 0.1 s once they are read, which takes 2.4 s. Memory peaks at about 440 MB.

## Setup

One laptop with 12 logical processors (12th Gen Intel(R) Core(TM) i5-12450HX), Linux containers, Ruby 3.4.13, Rails 8.1.4.1, Redis 7 and PostgreSQL 17 on in-memory storage. Other light work ran on the machine at the same time.

30 rounds without a surprise is good evidence but not proof. A failure that happens once in a hundred runs could still be missed. Concurrent, transaction and interruption scenarios are not part of these rounds. They ran in the integration suite several times, and in eight separate rounds of every safe and unsafe demo scenario per backend.
