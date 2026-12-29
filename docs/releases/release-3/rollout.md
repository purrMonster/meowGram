# v3 rollout (owner)

Nothing here has been run. Each part can be done on a different day, and the app
works after each. The fleet repository needs a small change of its own for the new
settings and secrets.

Use the shell function `dc` and the backup check from the
[R2 rollout](../release-2/rollout.md), sections 1 and 2.

The version numbers below are the first ones. Since 2026-12-29 these releases are called 0.x: 3.0.1 is
0.3.0, 3.1.0 is 0.3.1 and 3.2.0 is 0.3.2 ([table](../../../runbook.md)).

## 1. Back up and upgrade, lounge only

1. Stop the server, take a dump, copy it off the node and prove that it restores.
2. Note the running image digests.
3. Set `MEOWGRAM_VERSION=3.0.1` (3.0.0 lacks the pgx and go-jose security updates;
   the schema is the same), leave `MEDIA_ENABLED` and `NTFY_ENABLED` off, start.
   From 3.1.0 it's `MEOWGRAM_VERSION=3.1.0` with `WEB_PUSH_ENABLED` off too; schema
   11, and the way back below still works from it. 3.2.0 (schema 12) needs no new
   settings; 3.1.0 refuses to start on schema 12, so take the backup first.
4. Send a lounge message from an open 2.0.0 tab and from a fresh v3 one. Both arrive.

**Going back** is still possible: stop the server, run
`deploy/scripts/return_to_2.0.0.sql`, start 2.0.0.

## 2. iPhones

1. Open the site in Safari, Share, Add to Home Screen. People who already have the
   icon only need to close and open the app.
2. Look at the top and bottom edge: nothing is under the clock or the home
   indicator, in light and in dark mode.

## 3. Groups: the point of no return

Create a group, write in it, and check that a third person's list does not show it.
**From the first group message on, the way back is the backup only.**

## 4. Alerts

1. On the node: `(umask 077; openssl rand -hex 32 > deploy/secrets/ntfy-topic-key)`.
   The container's user must be able to read the file.
2. Set `NTFY_ENABLED=true` and `NTFY_TOPIC_KEY_FILE=/run/secrets/ntfy-topic-key`,
   restart the server.
3. On each iPhone: the bell next to your name, then follow the page to the test.
4. Lock the phone and have someone write. The alert arrives and names nobody.

ntfy.sh is a free public service with daily limits, and Apple decides when an alert
is delivered, so there is no guarantee.

## 5. Photos and videos

1. In Immich, create an ordinary account for meowGram and an API key with
   `asset.upload`, `asset.read`, `asset.view`, `asset.download` and `user.read`.
2. Put the key in `deploy/secrets/immich-api-key` on the node, never in chat or git.
3. Set `MEDIA_ENABLED=true`, `IMMICH_API_URL` and
   `IMMICH_API_KEY_FILE=/run/secrets/immich-api-key`, restart.
4. From an iPhone share a photo (HEIC) and a short video, in the lounge and in a
   group. Open both on another device, and check that they appear in Immich under
   the meowGram account.
5. The proxy in front must allow uploads of 90 MB and requests of several minutes.

This is also the first run against a real Immich: the tests here used a stand-in
that copies its answers.

## 5. Web Push (3.1.0)

1. On the node, a P-256 key that the container's user can read:
   `(umask 077; openssl ecparam -name prime256v1 -genkey -noout -out deploy/secrets/web-push-key.pem)`.
   Make it once: a new key means everyone turns notifications on again. (The fleet's
   own `prepare.sh` does this step on percolator.)
2. Set `WEB_PUSH_ENABLED=true`, `WEB_PUSH_KEY_FILE=/run/secrets/web-push-key.pem` and
   `WEB_PUSH_SUBJECT` (an e-mail address or the site's `https://` address), restart.
3. On an iPhone, from the Home Screen app: the bell next to your name, then **Turn on
   notifications**.
4. Lock the phone and have someone write. The notification arrives, and a tap opens
   that chat.

**Turning it off:** `WEB_PUSH_ENABLED=false` and restart; the app hides the option.
