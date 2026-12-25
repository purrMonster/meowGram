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

## Rules

`client/lib/src/theme/app_theme.dart` holds all of it. Screens take colours, sizes
and shapes from there.

- **Colour:** one accent, violet, on slightly violet neutrals. The top bar is dark
  in both modes because iOS draws a white clock over it.
- **Type:** Plus Jakarta Sans (SIL Open Font License), bundled, four weights. Digits
  of equal width for times and counts.
- **Shape:** 12 for controls, 16 for panels, 18 for bubbles. Only avatars and the
  message box are round.
- **Touch:** targets of 48 points.
- **Motion:** only to show a change, and none for people who asked for less.

Checked at 320, 390 and 1200 points wide, in light and dark, with text at twice the
size. Landing-page rules from the design skills were left out: this is an app.
