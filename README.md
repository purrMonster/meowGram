<p align="center">
  <img src="brand/meowgram-logo.svg" alt="meowGram" width="420">
</p>

# meowGram

A private cat-lounge chat for the purrBrews household: Flutter on web, Android,
iOS, Windows and macOS; a Go WebSocket/API server; PostgreSQL persistence.

## Design

- Authelia OpenID Connect sign-in using Authorization Code + PKCE.
- Bearer-authenticated HTTP APIs and one-use, 30-second WebSocket tickets.
- Messages are committed before broadcast; slow clients are evicted.
- A lounge for everyone, and groups that only their current members can read.
- Photos and videos stay in Immich; the server checks every view.
- Offline cache renders first; timestamp-and-UUID pagination fills reconnect gaps.
- Docker deployment with loopback port bindings and an external HTTPS proxy.
- A Flutter web/Nginx image and scheduled local PostgreSQL dumps.

The [runbook](runbook.md) is the configuration and operations reference.
[AGENTS.md](AGENTS.md) defines contribution rules and deployment boundaries.
Changes on review branches are not necessarily deployed.

## Repository

| Directory | Purpose |
|---|---|
| `client/` | Flutter UI, OIDC flow, cache, synchronization and notifications |
| `server/` | Go API, WebSocket hub, token verification and SQL migrations |
| `deploy/` | Compose stacks, builds, backups and scratch verification |

## Reproducible verification

Only Docker with Compose is required. Go, Flutter and PostgreSQL run in disposable
containers with pinned toolchains. No production environment files, credentials,
host ports or database volumes are used.

PowerShell:

```powershell
./deploy/scripts/verify.ps1
```

Linux/macOS:

```sh
sh deploy/scripts/verify.sh
```

The workflow runs Go tests with the race detector, Go vet, real PostgreSQL
migration/pagination tests, a dump/restore drill, Flutter analysis/tests and a
release web build. The scripts return failure if any check fails and clean up
their isolated stack, including a production Nginx container smoke check. Add
`-Android` (PowerShell) or `--android` (POSIX) to build a debug APK with a
synthetic Firebase configuration. Android SDK licenses are accepted inside that
scratch image; no Firebase account or signing credentials are needed. This APK
is for build verification only and cannot verify real push delivery. Downloads
need network access on the first run; Docker's image cache supports subsequent
runs. GitHub Actions runs both the standard and Android checks.

With local toolchains installed:

```sh
cd server && go test ./...
cd ../client && flutter pub get && flutter analyze && flutter test
```

Native platform builds additionally require their SDKs. Successful scratch tests
do not verify a live identity-provider registration, push delivery, device links,
macOS entitlements or off-host backup storage.

## Configuration and deployment

Use the tracked `.env.example` files and `client/config/*.json` as templates.
Real configuration belongs in ignored `.env`, `deploy/.env` and
`client/config/*.local.json` files. Never commit credentials, real domains or
signing material. Configure Authelia to issue signed JWT access tokens for the
API audience and align its client registration with the configured client ID.

See the runbook before deploying. The normal deployment stack is
`deploy/docker-compose.yml`; the scratch stack is `deploy/verify.compose.yml`.
Only the repository owner merges and authorizes changes to the live deployment.

## How bots sign in

People sign in through Authelia. Bots (programs such as pourOver and tabbyTally) can't do a browser
login, so they have their own, narrower way in:

1. **A bot is an LLDAP account** in one bot group (`BOT_LDAP_ALLOWED_GROUP`). meowGram keeps no bot
   passwords and issues no bot tokens.
2. **Every request carries HTTP Basic Auth** (the bot's uid and password), and only over HTTPS. Behind a
   reverse proxy, meowGram trusts the proxy's `X-Forwarded-Proto: https` only from the addresses in
   `BOT_TRUSTED_PROXY_CIDRS`. A bot reaches meowGram through the proxy, never the container directly.
3. **meowGram checks LLDAP on every request**, nothing cached: over `ldaps://` only, a read-only reader
   account (`BOT_LDAP_READER_DN`) looks the uid up, meowGram then binds as the bot to check its password,
   and the bot must be directly in the bot group. Wrong password: 401. Not in the group: 403. LLDAP
   unreachable: 503 with `Retry-After`.
4. **Basic Auth opens two routes only:** `GET /api/messages/sync` and `POST /api/messages`. Never the
   WebSocket, push, media or any group-management route.
5. **The first accepted request creates the bot's meowGram identity**, keyed by the LLDAP account's
   `entryUUID` (so a re-created account is a new bot) and shown by its uid. From then on people can add
   it to a group from the member picker.
6. **What a bot can read and write:** the lounge, and the groups a person has added it to. Sync with
   `scope=member` for both in one stream, or `channel_id=<id>` for one group; a send takes the same
   `channel_id`. Any other group answers 403. A bot never adds itself to a group.
   From 3.2 it can also write to one person with `recipient=<their Authelia sub>`: that opens their
   [private chat](docs/releases/release-3/bot-private-chats.md), until the person leaves it.
7. **Budgets and replays:** bots share the API budgets (`API_RATE_PER_MINUTE`, at least 30 with bots
   on); 429 and 503 carry `Retry-After`. Each send needs an `Idempotency-Key`: the same key and text
   gives back the first answer instead of a second message.

**When a bot gets 401, 403 or 503**, meowGram's log line `bot authentication rejected` says why. From
3.2.1 most rejections also have a `cause` (the bot itself still sees only the status):

| `cause` | Status | What to look at in LLDAP |
|---|---|---|
| `user_not_visible` | 401 | The reader found no such uid under `BOT_LDAP_BASE_DN`. Either the bot doesn't exist, or the reader isn't in `lldap_strict_readonly`: LLDAP shows any other account only itself, and logs `Unprivileged search, limiting results` |
| `password_rejected` | 401 | LLDAP refused the bot's password |
| `identity_changed` | 401 | The account was changed or re-created during the request; try again |
| `reader_rejected` | 503 | LLDAP refused the reader's password, the file in `BOT_LDAP_READER_PASSWORD_FILE` |
| (none), `reason=group_required` | 403 | The bot isn't directly in `BOT_LDAP_ALLOWED_GROUP` (the name must match exactly) |

It is off until `BOT_BASIC_AUTH_ENABLED=true`, and the `BOT_LDAP_*` settings are required then. The
settings are in the [runbook, §13.4 and §13.9](runbook.md#134-bot-authentication-gate-ust-232), the
wire contract in the [R2 API design](docs/releases/release-2/api-design.md) and the
[R2.1 channels proposal](docs/releases/release-2.1/channels-proposal.md), and a working client in
[`server/examples/lounge-bot`](server/examples/lounge-bot/README.md).

## Releases

[Version 3](docs/releases/release-3/README.md) adds private groups, photos and
videos through Immich, iPhone alerts through ntfy.sh and a new look. Photos and
alerts are off until the owner switches them on, see the [rollout](docs/releases/release-3/rollout.md).
Bots use the message API with Basic Auth gated by an LLDAP group.

Tagged releases (`vX.Y.Z`) publish domain-free packages: the server and web
images on GHCR, and Android, Windows, macOS and iOS apps on the GitHub Release.
The apps ask for your server's address on first launch and read its sign-in
settings from `/api/client-config`; the web image uses its own origin. See
[runbook §10.11](runbook.md#1011-published-packages--runtime-server-configuration).

## How this was built

AI coding agents wrote most of this code under the rules in [AGENTS.md](AGENTS.md), and I designed it, reviewed every change and did the merging.
