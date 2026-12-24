---
status: current
---

# Sentry tooling

How PodHaven's own Sentry tooling and the
[ios-app bundle's intake](../.agents/scripts/sentry-cli/README.md) are kept
working. [Sentry triage](sentry-triage.md) holds what reading an event takes.

## Sender location

[AppTelemetry](../Packages/AppTelemetry/README.md) sends no IP address, and
since 2026-12-23 the project's data scrubbing rule, which the intake's
[setup](../.agents/scripts/sentry-cli/README.md#setup) gives, drops the city,
region, and country that Sentry derives from an event's connection. Events
from before then can hold them.

## Log helpers

`analyze-sentry-logs` is PodHaven's own skill, with its log helpers beside the
bundle's: `fetch_sentry_logs.sh`, `collect_sentry_logs.py`, and
`filter_sentry_logs.py`. `.agents/scripts/sentry-cli/test_sentry_skills.sh`
tests them against live Sentry. They and the smokes below query Sentry's logs
through `bin/_sentry_api.py`.

## Controlled probes

The `bin/integration` probes behind the `bin/sentry-*-smoke` commands report
to the production Sentry project, so the smokes can verify delivery end to
end. Each probe that starts Sentry must tag its events `diagnostic-run`, and
one that sends logs must give them a `diagnostic-run` attribute;
`bin/tests/test_sentry_smoke.py` requires both. The intake, the triage
commands, and the helpers leave tagged events and logs out. A probe event
still joins any issue that shares its fingerprint and can regress it once
resolved: Sentry compares release versions without the bundle ID, so a probe
built from a newer marketing version sorts after the resolution's release. The
intake restores such a resolution instead of filing a recurrence.

Each probe needs its own `bin/<probe>-smoke`, whose `--build-only` mode
[full validation](swift-validation.md#podhavens-own-swift-phases) runs.

## Intake token

The internal integration "podhaven GitHub Sentry intake", slug
`podhaven-github-sentry-intake-1d9f4b`, has the scopes `event:read`,
`event:write`, `org:read`, and `project:read`. Its token, ID `11193353`, is
the `SENTRY_AUTH_TOKEN` secret of this repository's GitHub `sentry`
environment, which accepts only `main`; no other copy exists. It was verified
on 2026-12-21, when the project's feedback spam detection, which the intake
requires off, already was.

Sentry mints tokens only for a signed-in session, so the token came from the
owner's signed-in browser, through Sentry's
`POST /api/0/sentry-apps/<slug>/api-tokens/`. To replace it, mint a new one
the same way, store it with
`gh secret set SENTRY_AUTH_TOKEN --env sentry -R jubishop/podhaven`, and
delete the old one.
