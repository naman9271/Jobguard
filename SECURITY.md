# Security policy

## Supported versions

Only the latest release gets security fixes while the project is at 0.x.

## Reporting a problem

Please do not open a public issue. Use "Report a vulnerability" on the Security tab of the GitHub repository. Include the version, what you did and what happened.

There is one maintainer, so there is no guaranteed response time. You will get a reply, a fix or an explanation, and credit in the release notes if you want it.

## What counts

- JobGuard writing to, clearing or signalling something it does not own.
- A way around the environment, host, opt-in or ownership checks.
- Secrets or job arguments showing up in a default report.
- Report content that runs as script in the HTML report or breaks the XML.

Scenario files are Ruby and run with your permissions. Running an untrusted one is not a vulnerability in JobGuard. The [safety guide](docs/safety.md) explains the model.
