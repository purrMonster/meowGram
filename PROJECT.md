---
project: meowGram
status: active
status_reason: 0.3.4 (notifications show the message) is prepared for tagging; the fleet pins 0.3.3
resume_trigger: n/a
last_activity: 2026-12-28
last_reviewed: 2026-12-28
repo: https://github.com/purrMonster/meowGram
related: ["[[purrbrews]]", "[[pourover]]"]
tags: [project]
---

# meowGram

## What it is

A private household chat with an offline-first lounge and authenticated bot messaging.
Flutter on web, Android, iOS, Windows and macOS; Go API/WebSockets; PostgreSQL;
Authelia OIDC for people, LLDAP-checked Basic Auth for bots; Docker deployment.
See the [overview](README.md) and [current design](runbook.md).

## Current state

| Area | State | Evidence |
|---|---|---|
| Code | v3 built: lounge and private groups, photos and videos through Immich, iPhone alerts through ntfy.sh, new look. 3.1 adds Web Push (web app and iPhone Home Screen app) and keeps web sign-ins for a year without windows fighting over the refresh | [release 3](docs/releases/release-3/README.md), [runbook §16](runbook.md) |
| Release | v3.0.0 tagged on 2026-12-25 at `1f30125`; server and web images on GHCR. No GitHub Release page yet: the Apple job in run 51752257803 was cancelled because no Mac runner was free. 3.0.1 (version 3.0.1+6) is 3.0.0 plus PR 66's dependency updates: pgx 5.9.2, go-jose 4.1.6, gRPC 1.83.2, OpenTelemetry 1.47.0. No code, client or schema change (still schema 10). 3.1.0 (version 3.1.0+7) is PR 77: Web Push and the shared web token refresh; schema 11 (one new table), and `return_to_2.0.0.sql` still works from it. It is tagged and its images are on GHCR; run 52269414057 has no apps because the Apple job was cancelled. 3.2.0 (version 3.2.0+8) lets a bot [write to one person](docs/releases/release-3/bot-private-chats.md); schema 12 (one new table). Next is 0.3.3 (version 0.3.3+10): the redesign, PRs 83 and 84, no schema change; [versions restart at 0.x](runbook.md) (§20) | [v3.0.0](https://github.com/purrMonster/meowGram/tree/v3.0.0), [run](https://github.com/purrMonster/meowGram/actions/runs/51752257803), [PR 66](https://github.com/purrMonster/meowGram/pull/66), [PR 77](https://github.com/purrMonster/meowGram/pull/77) |
| Deployment | The fleet's main pins 3.2.0. Fleet PR 227 adds the Web Push settings, off by default; fleet PR 222 gives the `meowgram` Authelia client its year-long refresh token. | [fleet PR 227](https://github.com/purrMonster/purrbrews-containers/pull/227), [fleet PR 222](https://github.com/purrMonster/purrbrews-containers/pull/222) |
| Tests / CI | All local suites pass for v3; CI runs on its pull request | [matrix](docs/releases/release-2.1/verification-matrix.md) |

## Open points

- Owner: run the rename of the old releases to 0.x once PR 87 is merged ([runbook §20](runbook.md)).
- Owner: turn Web Push on as the [rollout](docs/releases/release-3/rollout.md), section 5, says.
- Web Push on a real iPhone (issue 75's done check) and the shared refresh in Safari have not been tried yet.
- Owner: the Dart jose Dependabot alert stays open by choice (the app already uses 0.3.5+2).
- Real Immich and real iPhones have not been tried yet; both are rollout steps.
- The fleet repository needs the new settings and two secrets.
- Bot pilot and Firebase key restrictions: [owner checks](docs/releases/release-2.1/owner-checks.md) O6 to O10 and O15.

## Branches

v3 is merged into `main` (PRs 63 and 64, 2026-12-25).
branches are merged. `rescue/feat/tabbytally-review-integration` is ARCHIVE ONLY and
must never be merged (it reuses migration number 000006).

## Key decisions

- 2026-10-07 · Claude review → 1.0.1 hardening (mandatory `aud`/`exp`, no real domains, loopback ports) · [runbook §12.9](runbook.md#129-release-101-resolution)
- 2026-10-17 · Release → epic → task branch layers, owner merges every layer · [runbook §13.2](runbook.md#132-release-branch-hierarchy-2026-10-17), [AGENTS.md §1](AGENTS.md)
- 2026-10-18 · Bot accounts may use Basic Auth on send/sync only, validated against LLDAP · [runbook §13.4](runbook.md#134-bot-authentication-gate-ust-232)
- 2026-10-21 · Scope split: R2 = API only, R2.1 = channels, R3 = Immich media · [runbook §13.7](runbook.md#137-other-completed-work-and-approved-release-scope-2026-10-21)
- 2026-10-22 · Production pulls versioned GHCR images (no `latest`); builds move to a dev override · [ghcr-rollout-decision.md](docs/releases/release-2/ghcr-rollout-decision.md)
- 2026-10-22 · Disabling bots + old image is not a rollback; guarded Recovery A/B only · [runbook §14](runbook.md#14-r2-release-readiness-and-ghcr-rollout-2026-10-22)
- 2026-10-23 · R2.1 = lounge (`channel_id` null) + member groups, 1:1 is a 2-member group · [ADR 002](docs/releases/release-2.1/adr-002-membership.md)
- 2026-10-23 · Fail-closed startup when DB schema is ahead of the binary · [ADR 001](docs/releases/release-2.1/adr-001-schema-compatibility.md)
- 2026-12-24 · v3 is one release with groups, media, alerts and the new look · [release 3](docs/releases/release-3/README.md)
- 2026-12-24 · Everyone uses iPhones; alerts go through the hosted ntfy.sh · [alerts contract](docs/releases/release-3/alerts-contract.md)
- 2026-12-29 · Versions restart at 0.x, from 0.3.3 · [runbook §20](runbook.md)
- 2026-12-31 · Web Push notifications show the sender and the message, for everyone; ntfy and Firebase stay without content · [contract](docs/releases/release-3/web-push-contract.md)
- 2026-12-28 · A bot may open a private chat with one person and is refused after they leave · [contract](docs/releases/release-3/bot-private-chats.md)

## How to resume

1. Read [AGENTS](AGENTS.md), then [release 3](docs/releases/release-3/README.md).
2. Only Docker is needed: `sh deploy/scripts/verify.sh` and the `verify-*.sh` beside it.

## Questions for Roastmaster

- Should bots be switched on before or after groups, and under which account names?

## Card history

- 2026-10-23 · created by Claude (Opus 5.5)
- 2026-10-25 · updated by Codex
- 2026-12-24 · updated by Claude for v3
- 2026-12-25 · release, deployment and open points brought up to date by Claude after the 3.0.0 tag
- 2026-12-26 · 3.0.1 security release prepared by Claude
- 2026-12-28 · 3.1.0 release prepared by Claude
- 2026-12-28 · 3.2.0 (bots write to one person) prepared by Claude
- 2026-12-29 · versions restart at 0.3.3, prepared by Claude
- 2026-12-31 · 0.3.4 (notifications show the message) prepared by Claude
