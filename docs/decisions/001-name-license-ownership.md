# ADR-001: Name, license and ownership

**Decision.** The gem is called `jobguard`, licensed under MIT, and owned by Naman Jain.

**Why.** The name was free on RubyGems on 24 December 2026. MIT matches Rails, Solid Queue and GoodJob. Sidekiq OSS is LGPL-3.0; JobGuard does not include or link it at install time, it only uses the copy already in the application's bundle.

**Consequences.** The name is not reserved until the first release. Unrelated GitHub projects use the same name. A trademark check is still open and should happen before publishing.
