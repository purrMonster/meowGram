# Design notes (v3)

The brand stays: the cat, violet, a light touch in the words. What changed is
everything that made the app look like a developer's test page.

## What was wrong in 2.0.0

| Finding | Weight | Change |
|---|---|---|
| In the iPhone Home Screen app, the clock covered the header and the home indicator covered the message box. Flutter reports no safe areas in browsers | Critical | The page measures them and passes them on |
| Sign-in led with a table of domains, issuer and client id | High | One button. The table is under "Server details" |
| A strip with the socket address stood above every chat | High | Removed. A lasting interruption is announced in words, with a Retry button |
| Three canned replies always took a row above the keyboard | High | Shown only in an empty chat |
| Text of 10 to 12 points in grey | High | 16 for messages, at least 12 elsewhere, contrast of 4.5 to 1 or more, tested |
| Every message repeated its sender; there were no dates | Medium | Messages in a row share a name; days are labelled |
| Double ticks suggested that messages had been read | Medium | Removed; the app does not know that |
| Raw user ids and a red sign-out button in the sidebar | Medium | Removed; quieter button |
| Message text was missing for screen readers on the web | Medium | Readable |

## Rules (since the redesign of 2026-12-29)

The household's cats are the design; everything else stays quiet. `client/lib/src/theme/`
holds all of it. Screens take colours, sizes and shapes from there.

- **Cats:** everyone has a coat (`cats.dart`): a face, a bubble colour in light and dark, and a
  light. The first message of a run has ears. The name always stands beside it as text, so nobody
  has to know the colours.
- **Light:** two soft glows of the chat's cats behind the messages. How strong depends on the
  colour: text on it keeps a contrast of 4.5 to 1.
- **Glass:** only for what floats over scrolling content: the bar, the message box, the column on
  computers, round buttons. Never for messages. Solid for people who ask for more
  contrast, and nearly solid without a blur in phone browsers, where the blur made the app lag.
- **Colour:** one accent, violet, for what can be tapped and for your own messages.
- **Type:** Figtree, and Gabarito for the few big titles (both SIL Open Font License), bundled.
  17 for messages, at least 13 elsewhere.
- **Shape:** 16 for fields, 20 for cards and bubbles. What floats is fully round.
- **Touch:** targets of 48 points, 44 in the message box.
- **Motion:** only to show a change, and none for people who asked for less.
- **Light and dark** follow the device. There is no switch in the app.

Contrast is tested for every coat and light, in both modes (`test/look_test.dart`), and the
screens at 320 points wide with text at twice the size.
