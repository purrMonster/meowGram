# meowGram v3

Private groups, photos and videos through Immich, iPhone alerts through ntfy.sh,
and a new look. Built 2026-12-24 as one release (3.0.0+5), on the owner's
instruction that v3 is "the new version with all the features". It contains what
was planned as R2.1 (epics 2 to 5) and R3 (media).

Not deployed and not tagged. See the [rollout](rollout.md), the
[media contract](media-contract.md), the [alerts contract](alerts-contract.md),
the [design notes](design.md) and the
[verification matrix](../release-2.1/verification-matrix.md).

## What people get

- **Lounge and groups.** The lounge stays open to everyone on the server. A group
  can be read only by its current members, who also see what was said before they
  joined. Removing someone closes their connection at once.
- **Photos and videos.** Stored in Immich, seen only by people who can currently
  read the message. Older apps show them as text.
- **Alerts** on a locked iPhone through the ntfy app. They say only "meowGram:
  New message", and only about messages still unread after four seconds.
- **A new look** with light and dark modes, large-text support, and room for the
  iPhone's notch and home indicator.

## Decisions made while building

The owner asked for these to be taken without waiting. All can be revisited.

| Decision | Reason |
|---|---|
| Photos post in one request that uploads and creates the message | No half-finished uploads to clean up; a repeated request returns the same message |
| The Immich key stays on the server, on a dedicated non-admin account | A key in an app is a key for everyone |
| meowGram never deletes in Immich | A mistake here must not cost a photo |
| ntfy topics are derived from one secret file | No private mapping file to maintain by hand; the app shows each person their own |
| Alerts carry no link | It would tell ntfy.sh the household's address, and iOS opens it in Safari rather than in the Home Screen app |
| Everything new is off by default | Upgrading changes nothing until the owner turns it on |

## Going back to 2.0.0

Possible with `deploy/scripts/return_to_2.0.0.sql`, keeping every message, **until
the first message in a group**. 2.0.0 would show group messages to everyone, so
after that the script refuses, and the only way back is the backup taken before
the upgrade.

## Known limits

- Installed phone apps have no button for saving a photo. The web app has one.
- A photo that is still uploading is lost if the app is closed.
- On Windows a video opens in the default player.
- With a screen reader in a browser, the message box needs a second tap after
  sending. 2.0.0 does the same.
- Real Immich, a real iPhone and Apple's delivery of alerts could not be tested
  here. They are in the [rollout](rollout.md).
