# The iPhone share menu

iPhones don't let a Home Screen web app receive shared files
([WebKit bug 194593](https://bugs.webkit.org/show_bug.cgi?id=194593)). A Shortcut
can: "Send to meowGram" sits in the share menu for photos and videos, asks which
chat, and posts them through the server into Immich like any other upload.

## Setting it up

In meowGram, tap your cat, then **Add to the share menu** (on a wide screen, the
share icon next to your name). It shows on Apple devices, when the server has
photos switched on.

1. **Make a code** and copy it.
2. **Get the Shortcut**, open the downloaded file, tap Add Shortcut.
3. In Shortcuts, tap the three dots on it and replace the text in the box at the top
   with the code. (Apple's import questions could ask for it, but on macOS 27 that
   dialog came back for ever.)
4. In Photos: Share, **Send to meowGram**, pick a chat. Allow the two questions the
   first time.

## The key

A Shortcut can't sign in through Authelia, so it holds a key: the owner approved
this exception on 2026-12-31. The setup code is `<server address>#<key>`.

- One per person. Making a new one, or turning it off, ends the old one at once.
  It ends by itself after 365 days.
- It lists that person's chat names and posts photos and videos as them. Nothing else.
- The database holds its SHA-256 only (`share_keys`, schema 13).
- It outlives an Authelia account. When someone leaves the household, also run
  `DELETE FROM share_keys WHERE user_sub = '<their sub>';`.
- Someone who shares their own copy of the Shortcut shares their key with it.

## Requests

| Request | Who | Answer |
|---|---|---|
| `GET /api/share-key` | Signed in | `200` with `created_at`, `expires_at`, `last_used_at`, or `404` |
| `POST /api/share-key` | Signed in | `201 {"key"}`, the only time it is shown |
| `DELETE /api/share-key` | Signed in | `204` |
| `GET /api/share/chats` | Key | `200 {"chats": [names]}`, most recent first |
| `POST /api/share` | Key | The bare file as the body, `X-Meowgram-Chat: <name, percent-encoded>`. `201` with the message |

- Errors carry a `message` that the Shortcut shows. No `id` in the answer means not sent.
- The chat goes by name, because a Shortcut's list shows names. Chats that would look
  alike all get the start of their ID, so a photo can't land in the wrong one.
- Size limits, budgets and file checks are those of [media](media-contract.md). There is
  no upload key: sharing twice posts twice.
- The app learns the path from `media.share_key_path` in `/api/client-config`.

## Changing the Shortcut

`client/shortcut/build.py` writes it, and its first lines say how to sign it on a Mac.
Commit the signed file as `client/web/send-to-meowgram.shortcut`. People add it again
to get a new version.
