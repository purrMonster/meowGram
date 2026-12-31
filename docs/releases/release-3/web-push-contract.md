# Web Push contract (3.1)

Notifications in browsers and Home Screen apps through the standard Web Push
protocol (RFC 8030, 8291, 8292), signed with the server's own VAPID key. No app
store, Firebase project or Google account is involved. Off by default.

- **Who gets one:** exactly as for [ntfy alerts](alerts-contract.md): four seconds
  after the message, current members who have it unread, have not muted the chat
  and did not write it, combined for `PUSH_COALESCE_INTERVAL`. Each person can
  have up to 10 devices; the oldest goes first.
- **What it says:** since 0.3.4, who wrote and the start of the message, up to 160
  characters on one line. The title adds the group's name or "Lounge"; a private chat
  has only the sender. Each person sees the newest message they haven't read, never
  their own, so a burst shows the last one. A photo or video says "📷 Photo" or
  "🎬 Video" and its caption. It also carries the conversation's id (empty for the
  lounge), so a tap opens that chat. Until 0.3.3 it said only "New message".
- **Who can read it:** the payload is encrypted for the device, so the push service
  (Apple, Google, Mozilla, Microsoft) sees only that an alert was sent, its size and
  time. Whoever holds the phone can read it on the lock screen, bot messages included.
  An alert already on a phone stays there after the person leaves the chat. ntfy and
  Firebase alerts still say only "New message", because those services could read more.
- **Where it goes:** only to the push services of the browsers people use
  (`*.push.apple.com`, `fcm.googleapis.com`, Mozilla's, `*.notify.windows.com`),
  over https. Any other endpoint is refused at registration and again before
  each send, so a signed-in person can't make the server post elsewhere.
- **iPhone and iPad:** iOS 16.4 or newer, with meowGram added to the Home Screen
  and opened from there. Safari asks for permission only after a tap, which is
  what the "Turn on notifications" button is for.
- **Sign-out** ends the browser's subscription; the server drops the endpoint
  the first time its push service answers 404 or 410.

| Request | Answer |
|---|---|
| `PUT /api/push/web` with `PushSubscription.toJSON()` | `204`; `400` for an unknown push service or bad keys |
| `DELETE /api/push/web` with `{"endpoint"}` | `204`, for the caller's own device only |

Bots get 401. `/api/client-config` has `web_push: {"path", "key"}` only while it is
on; `key` is the public VAPID key a browser subscribes with.

| Variable | Default | |
|---|---|---|
| `WEB_PUSH_ENABLED` | `false` | |
| `WEB_PUSH_KEY_FILE` | | Required when enabled: a P-256 private key in PEM (`openssl ecparam -name prime256v1 -genkey -noout`). Replacing it means everyone turns notifications on again |
| `WEB_PUSH_SUBJECT` | | Required when enabled: an e-mail address or `https://` URL where a push service can reach the operator |
| `WEB_PUSH_TIMEOUT` | `10s` | Per request, at most 30 s |

Turning it off: `WEB_PUSH_ENABLED=false` and restart; the app hides the option.
Taking it out entirely: migration 11's down step drops `web_push_subscriptions`,
which holds only push addresses that devices make again.
