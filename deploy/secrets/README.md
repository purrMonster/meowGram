# deploy/secrets

Host-local secrets, mounted read-only into the server container at `/run/secrets`.
Everything here except this README is gitignored.

- `fcm-service-account.json`: Firebase service account for push notifications.
  Set `GOOGLE_APPLICATION_CREDENTIALS=/run/secrets/fcm-service-account.json` in
  `deploy/.env`. Leave it unset to disable push.
- `immich-api-key`: key of a dedicated, non-admin Immich account, for photos and
  videos. Set `IMMICH_API_KEY_FILE=/run/secrets/immich-api-key`.
- `ntfy-topic-key`: `openssl rand -hex 32`. Everyone's private alert topic is
  derived from it, so replacing it means everyone must subscribe again. Set
  `NTFY_TOPIC_KEY_FILE=/run/secrets/ntfy-topic-key`.
