# Interview and pilot guide (JG-01, JG-29)

**No interview or pilot has taken place yet.** This page is the plan and the place to record them. Leave rows empty until something real has happened.

The specification asks for at least five interviews, two independent trial users before the scope grows, and three pilots in real applications before 1.0.

## Who to ask

People who run background jobs in a Rails app with real consequences: payments, emails, imports, webhooks. Include some who do not use Sidekiq, and at least one queue maintainer.

## Questions

Ask about what they did, not whether they like the idea.

1. Which queues do you use, and how do you test jobs in CI today?
2. Which bug with retries, duplicates, transactions or a stopped worker got past your tests? What did it cost?
3. Have you tried a real worker in a test suite? What stopped you?
4. What is the smallest helper you would add to your Gemfile?
5. Which tool already covers this for you? Would you rather have it in Rails or in your queue?
6. Would you try a prototype on a project that is not in production, and tell us what happened?

Do not show JobGuard before question 6.

## Recording

Ask before you write down a name, a company or a quote. Keep code and incident details private unless they agree.

| Date | Role and queue | Problem they described, in their words | What they do today | Would try it | May be quoted |
|---|---|---|---|---|---|
| | | | | | |

## Pilots

Give people the [quickstart](../quickstart.md) and do not help unless they are stuck. Note where that happens.

| Date | Application and backend | Minutes to first scenario | Where they got stuck | Bug found in their job | Still using it after a month |
|---|---|---|---|---|---|
| | | | | | |

## Deciding

- **Go on** if at least two people outside the project ran it on their own jobs and would keep it.
- **Go smaller** if they only want one part, such as the retry check.
- **Go upstream** if they would rather have it in an existing gem. Take the evidence there.
- **Stop** if nobody can name a bug it would have caught.
