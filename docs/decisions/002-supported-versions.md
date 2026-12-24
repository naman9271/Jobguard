# ADR-002: Supported versions

**Decision.** Ruby 3.3 and newer, with Rails 8.0 and 8.1. Only the exact combinations in [adapter support](../adapter-support.md) are called tested. Other versions run, but the result carries a note.

**Why.** Rails 7.2 reached end of life in August 2026 and Ruby 3.2 in April 2026. A list of tuples is honest and cheap; a full matrix would mostly repeat itself.

**Consequences.** `TESTED_VERSIONS` in each adapter must be updated together with the CI tuples. Rails 8.0 support ends in January 2027 and will be dropped in a minor release after that. The gemspec does not pin Rails or any backend, because they are the application's choice.
