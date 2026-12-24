# R2.1 merge queue

Only the owner merges. #51 is merged into main. P0.4 containerised baseline passed
on main 1f39e07; see log/2026-10-23-P0-kickoff.md. Host SDKs are not required.

1. #52 docs/r2.1-kickoff → release/r2.1 | merge after nothing |
   records baseline, archive restriction and branch hierarchy.
2. #53 docs/ust-2.1.1.1-contracts → feat/r2.1-epic-1-channels | merge after nothing |
   freezes executable HTTP fixtures; unblocks UST-2.1.1.2 after owner merge.

## Published integration branch map

All six refs initially published at 1f39e072211b1b441c1421e70542ee20a6370af5.
No direct integration commits or subsequent agent pushes permitted.

| Branch | Parent / PR target |
|---|---|
| release/r2.1 | main |
| feat/r2.1-epic-1-channels | release/r2.1 |
| feat/r2.1-epic-2-delivery | release/r2.1 |
| feat/r2.1-epic-3-client | release/r2.1 |
| feat/r2.1-epic-4-ntfy | release/r2.1 |
| test/r2.1-epic-5-verification | release/r2.1 |
| docs/r2.1-kickoff | release/r2.1 |
| docs/ust-2.1.1.1-contracts | feat/r2.1-epic-1-channels |

The owner's kickoff naming supersedes the earlier epic-1-conversations name.
rescue/feat/tabbytally-review-integration is archive-only, NEVER a merge/PR source.
UST-2.1.1.4 published 2026-10-28:
- [#59](https://github.com/purrMonster/meowGram/pull/59)
  feat/ust-2.1.1.4-message-api → feat/r2.1-epic-1-channels | stacked on #58 |
  merge after #58 and Claude review; completes epic1 task work, then doc-fold.
  UTC533 / IST533, contracts78+actual-tag replay per timezone; see October28 log.

Only the owner merges. Updated 2026-10-27 for approved fast-track sequencing.

1. [#58](https://github.com/purrMonster/meowGram/pull/58)
   feat/ust-2.1.1.3-conversations → feat/r2.1-epic-1-channels | stacked on none |
   merge after Claude review; unblocks UST-2.1.1.4 (already stacked locally).

Completed prerequisites, verified before branching:
- #51 approved plan → main.
- #52 kickoff → release/r2.1 (d881890); its release-level branch map remains authoritative.
- #53 frozen contracts → feat/r2.1-epic-1-channels (3c03772).
- #55 PROJECT.md → main (76f722a); no main/sibling commits imported into this task.
- #56 schema → feat/r2.1-epic-1-channels (7da19e4); merged parent incorporated
  into #58 without rebasing at 9e80d67, with identical source tree.
- #57 ntfy spike → feat/r2.1-epic-4-ntfy (479b5a5); publisher still waits for
  epic 2's provider interface through release/r2.1 and the owner-merged sync.

UST-2.1.1.3 starts from #56 at 84493e4 under owner-approved same-epic stacking;
its PR targets feat/r2.1-epic-1-channels and requires Claude review before merge.
The #56 parent sync is complete; fresh verification is recorded in the
[2026-10-27 log](log/2026-10-27-UST-2.1.1.3-parent-sync.md).
No implementation commits on integration branches.
STOP after pushing this revision and updating #51. Create release/r2.1 and declared
epic/task layers only after explicit implementation authorization. No new PR.
R2 publication queue entry is complete (#50); media remains outside R2.1.

## Fast-track implementation — 2026-10-25 (epic 4)

The owner authorized implementation after #51 and explicitly allowed the ntfy
spike with a recommended pinned upstream version while O2 remains pending; the
planning-only STOP above is historical and superseded by that authorization.

- #57 docs/ust-2.1.4.1-ntfy-contract → feat/r2.1-epic-4-ntfy | merge after nothing |
  independent UST-2.1.4.1 spike, unblocks 4.2 once epic 2 provider contract is
  integrated and synced. https://github.com/purrMonster/meowGram/pull/57
  UTC/IST: Go 166 passes + 3 existing fixture skips each; ntfy 13 checks each;
  vet and restore pass. O2 inventory/O3 real setup/O4 phone/O5 controls pending.
  No mandatory Claude gate for this task. Owner merges only.
Only the owner merges. Updated 2026-10-28 under approved fast-track sequencing.

1. [#58](https://github.com/purrMonster/meowGram/pull/58)
   feat/ust-2.1.1.3-conversations → feat/r2.1-epic-1-channels |
   stacked on none | Claude review required | unblocks scoped messaging.
2. [#59](https://github.com/purrMonster/meowGram/pull/59)
   feat/ust-2.1.1.4-message-api → feat/r2.1-epic-1-channels |
   stacked on #58 | merge after #58 and Claude review | closes epic 1 tasks.
3. [#60](https://github.com/purrMonster/meowGram/pull/60)
   test/r2.1-verification-scaffold → test/r2.1-epic-5-verification |
   stacked on none | merge after nothing | independent actual-tag decoder probe.

Independent verification scaffolding: test/r2.1-verification-scaffold targets
test/r2.1-epic-5-verification, starts from its remote 1f39e07, and imports no
unmerged implementation. Its actual-tag decoder probe is preparatory only;
UST-2.1.5.1 and 5.2 remain blocked on owner-integrated epics 1–4.

Completed prerequisites:
- #51 plan → main; #52 kickoff → release/r2.1.
- #53 frozen contracts → epic 1; #55 project card → main.
- #56 schema → epic 1 at 7da19e4; #58 incorporated the parent without rebasing.
- #57 ntfy spike → epic 4 at 479b5a5; publisher still waits for epic 2's provider
  contract through release/r2.1 and the owner-merged sync.

After task merges, open the epic doc fold, epic → release and independent
release → next-epic sync PRs. No implementation commits on integration branches.
