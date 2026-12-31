# Alerts contract (v3)

Replaces the recipients file and the required publisher token of the
[October contract](../release-2.1/ntfy-contract.md). Its rules on content, retries,
redirects and redacted errors still hold.

- The provider is the hosted **ntfy.sh** unless `NTFY_BASE_URL` names another server.
- Each person has one topic: `meowgram-` and 26 characters of
  HMAC-SHA256(key file, user id). On ntfy.sh whoever knows a topic can read it, so
  it is a password. It is shown only to its owner.
- An alert says "meowGram: New message", with no name, text, group or link.
  This stays so on purpose: ntfy.sh could read more. [Web Push](web-push-contract.md)
  is encrypted for the phone and does show the message, since 0.3.4.
- It is sent four seconds after the message, to current members who have it unread,
  have not muted the chat and did not write it. Further messages in the same chat
  are combined for `PUSH_COALESCE_INTERVAL`.
- ntfy.sh and Apple can see when a topic gets an alert, and the server's address.
- Leaving meowGram does not unsubscribe the ntfy app; nothing more is sent to it.

| Request | Answer |
|---|---|
| `GET /api/alerts` | `{"server", "topic"}` of the signed-in person |
| `POST /api/alerts/test` | `204`; `502` if ntfy refused; `429` after three in a row |

Bots get 401. `/api/client-config` has `alerts_path` only while alerts are on.

| Variable | Default | |
|---|---|---|
| `NTFY_ENABLED` | `false` | |
| `NTFY_BASE_URL` | `https://ntfy.sh` | HTTPS only |
| `NTFY_TOPIC_KEY_FILE` | | Required when enabled, 32 characters or more. Replacing it means everyone subscribes again |
| `NTFY_TOKEN_FILE` | | Only for servers that require sign-in to publish |
| `NTFY_TIMEOUT` | `5s` | |
| `PUSH_COALESCE_INTERVAL` | `30s` | |
