# Media contract (v3)

Replaces the October draft of UST-2.1.0. Differences: one request instead of an
upload followed by a message, so there is no unattached state; and access follows
the message, not the uploader.

## Sharing

`POST /api/media`, bearer token, multipart in this order:

| Part | Rule |
|---|---|
| `upload_key` | UUID, repeated on every attempt. The same key returns the same message |
| `channel_id` | Group; left out for the lounge |
| `caption` | Optional, up to 4,000 characters; the app stops at 1,000 |
| `created_at` | Optional, when the picture was taken |
| `file` | Last |

`201` returns the message with `media: {id, kind, caption}`. Its `text_content` is
"📷 Photo" or "🎬 Video" with the caption, which is what bots and older apps show.
The type is decided from the file's first bytes, not its name. HEIC and .mov are
accepted.

## Reading

`GET /api/media/{id}/{thumbnail|preview|original|video}`. The server checks on
every request that the person can currently read the message. Everyone else gets
the same 404 as for an id that does not exist. Bots get 401.

The app sends the chosen file byte for byte, and Immich keeps it that way. What people
see depends on the form:

- **Chat:** the thumbnail, then the preview, scaled to cover the square tile at the
  screen's own resolution.
- **Full screen:** the preview (Immich's default is 1440 pixels on the short side, JPEG
  quality 80), then the original, at most 4096 pixels on the long side so phones can
  draw it. If the original can't be loaded or read, the preview stays. Opening a photo
  therefore downloads all of it.
- **Download:** the original.

An iPhone may convert a photo to JPEG, or make it smaller, before the web app gets it.
That is set under Options in the photo picker; a web page can't change it.

## Immich

Calls used are the same in the Immich SDK 3.3.3, 3.4.1 and 4.0.1. The account is a
dedicated one without admin rights; its key needs `asset.upload`, `asset.read`,
`asset.view`, `asset.download` and `user.read`. Nothing is ever deleted there.

## Settings

| Variable | Default | |
|---|---|---|
| `MEDIA_ENABLED` | `false` | |
| `IMMICH_API_URL` or `IMMICH_DOMAIN` | | Plain http only for this machine or a container name |
| `IMMICH_API_KEY_FILE` | | Required when enabled |
| `IMMICH_CA_FILE` | | Private certificate authority |
| `MEDIA_IMAGE_MAX_MIB` | `40` | |
| `MEDIA_VIDEO_MAX_MIB` | `90` | Cloudflare's free plan stops at 100 MB |
| `MEDIA_UPLOAD_TIMEOUT` | `10m` | |
| `MEDIA_RATE_PER_MINUTE`, `MEDIA_RATE_BURST` | `600`, `120` | Per person |
