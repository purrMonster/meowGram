---
project: meowGram
status: active
status_reason: 3.0.0 is tagged and its images are published (2026-12-25); the fleet still pins 2.0.0, and fleet PR 146 pins 3.0.0
resume_trigger: n/a
last_activity: 2026-12-25
last_reviewed: 2026-12-25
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
| Code | v3 built: lounge and private groups, photos and videos through Immich, iPhone alerts through ntfy.sh, new look | [release 3](docs/releases/release-3/README.md), [runbook §16](runbook.md) |
| Release | v3.0.0 tagged on 2026-12-25 at `1f30125`; server and web images on GHCR. No GitHub Release page yet: the Apple job in run 51752257803 was cancelled because no Mac runner was free | [v3.0.0](https://github.com/purrMonster/meowGram/tree/v3.0.0), [run](https://github.com/purrMonster/meowGram/actions/runs/51752257803) |
| Deployment | The fleet pins 2.0.0; purrbrews-containers PR 146 pins 3.0.0 (open, checks pass). The live web app reported 2.0.0 on 2026-12-25 | [fleet PR 146](https://github.com/purrMonster/purrbrews-containers/pull/146) |
| Tests / CI | All local suites pass for v3; CI runs on its pull request | [matrix](docs/releases/release-2.1/verification-matrix.md) |

## Open points

- Owner: re-run only the failed jobs of run 51752257803 and publish the draft release; merge fleet PR 146 once percolator's backup is proven, then follow the [rollout](docs/releases/release-3/rollout.md).
- Real Immich and real iPhones have not been tried yet; both are rollout steps.
- The fleet repository needs the new settings and two secrets.
- Bot pilot and Firebase key restrictions: [owner checks](docs/releases/release-2.1/owner-checks.md) O6 to O10 and O15.
- [Dependabot alerts](https://github.com/purrMonster/meowGram/security/dependabot) need a look by the owner; agents cannot read them.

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
