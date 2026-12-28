# Bots writing to one person (3.2)

A bot can write to one person in their private chat. It asks for nothing else: the
chat opens with the first message. Bots still can't list people, chats or members,
and Basic Auth still opens only `POST /api/messages` and `GET /api/messages/sync`.

## Request

```http
POST /api/messages
Authorization: Basic <the bot's LLDAP uid and password>
Content-Type: application/json
Idempotency-Key: reminder-2026-12-28-plants

{"text_content": "Water the plants", "recipient": "<the person's Authelia sub>"}
```

- `recipient` is the `sub` from the person's Authelia ID or access token, unchanged.
- Leave `channel_id` out. `recipient` with `channel_id`, even `null`, is a 400.
- `recipient` that is `null` or empty is a 400, never a message in the lounge.
- Only bots can send `recipient`; a person starts chats in the app.

## Answers

| Status | `error` | When | What the bot should do |
|---|---|---|---|
| `201` | | Stored. The body is the usual message; `channel_id` is the private chat | Done |
| `400` | `invalid_request` | `recipient` null, empty or too long, or sent with `channel_id` | Fix the request |
| `400` | `invalid_text`, `invalid_key`, `invalid_body` | As for every send | Fix the request |
| `401` | `unauthorized` | Wrong bot credentials | Stop, tell the operator |
| `403` | `forbidden` | The account is not in the bot group, or the request did not arrive over HTTPS | Stop, tell the operator |
| `403` | `recipient_unavailable` | The person has never signed in to meowGram, or has left the chat with this bot, or removed the bot from it. The answer doesn't say which | Don't retry this message; use another way to reach them |
| `409` | `idempotency_conflict` | The key was used for another text, person or chat | Fix the key |
| `429` | `rate_limited` | Too many requests | Same key and body again after `Retry-After` |
| `503` | `unavailable` | Database or directory unavailable | Same key and body again after `Retry-After` |

The same key, text and person give back the first answer, byte for byte, without a
second message, for as long as keys are kept (at least 168 hours). That is also
refused with `recipient_unavailable` once the person has left.

Servers before 3.2 answer `400 invalid_body` to `recipient` and store nothing.

## Which chat

- One private chat per bot and person: its members are exactly those two. If the
  person already started an unnamed chat with the bot, that one is used.
- The person may rename it; it stays the same chat.
- If someone else is added to it, the next message goes to a new private chat, so it
  never reaches a third person.
- If the person leaves, or removes the bot, the bot is refused and never opens
  another chat. The person can undo that by starting a chat with the bot in the app.
- The person's replies reach the bot through `GET /api/messages/sync`, with
  `scope=member` or `channel_id=<the chat>`.
- Unread count, mute and alerts work as in any chat.

## Schema

Migration 12 adds `bot_direct_chats` (bot, person, chat). It is what remembers that
someone left, so its down step keeps it. A server before 3.2 refuses to start on
schema 12: take a backup before upgrading. `return_to_2.0.0.sql` accepts it, under
its usual condition that no group has a message.
