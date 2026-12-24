# Weekly card review: runbook (draft)

**Draft, 23 December 2026. Not in use yet, and no review has been run with it.**
The points at the end have to be settled first.

Once a week, German gets one page with suggested changes to his cards. He
chooses. Only what he chose is applied.

> **No card is deleted before German has seen that card and said yes to deleting
> it, with a verified backup taken first.** A `delete` or `dislike` mark in the
> app asks for the card to be shown. It is not the yes.

This repository is public. Card texts, German's choices, his preferences,
receipts with card ids, and backups stay in the private review folder (`$REVIEW`
below). They never go into a commit, a pull request or a log.

## Part one: propose (weekly, reads only)

Part one never writes to Anki or the cloud and never closes a flag.

1. **Look back.** Is an earlier batch half applied? Stop and say so. Has German
   returned choices? Record them; don't apply them.
2. **Check the backup.** The latest regular cloud backup is recent and passes its
   own check. Note which one it is. If it doesn't, the review can still go out,
   but nothing may be applied.
3. **Make the list.** Work from a copy of merged `main`, never the active
   checkout. The window starts where the last recorded one ended. The list holds:
   - every card reviewed in the window;
   - every card with an open `dislike` or `delete` mark, reviewed or not, because
     the app hides it until it is settled;
   - open notes left by earlier reviews.

   Liked cards show his taste and are not work items. If a read fails, the count
   is unknown, never zero.
4. **Review the cards** by `docs/card-golden-standard.md`. Keeping a good card is
   a success. A disliked card always gets a better version; deletion may stand
   beside it as a second option. Don't repeat a suggestion he has turned down. A
   fresh reader checks changed facts against sources.
5. **Build the page.** One file that opens offline.
   - Deletions come first, in their own section: the full card, why, and which
     card still covers the fact. Choices: *Delete it*, *Keep card*, *Undecided*.
   - Then changes, old and new side by side: *Keep original*, *Use suggestion*,
     *Undecided*. New cards last.
   - If a change makes an explainer wrong, its fix is shown with the card.
   - Everything starts as *Undecided*. The exported choices carry the batch id
     and the SHA-256 of the batch file.
   - Check it: formulas draw, a choice survives a reload, nothing scrolls
     sideways on a narrow screen.
6. **Give it to German and stop.** Say how many changes, deletions and new cards
   there are, and how many cards stay hidden until he decides.

## What counts as his yes

| Counts | Doesn't count |
|---|---|
| *Delete it* on that card, plus "apply this batch" | The mark in the app |
| German naming the card and saying it can go | *Undecided*, or no answer |
| | "Do what you think is best" for a whole batch |
| | A yes from an earlier batch, or for a card whose text has changed since |

## Part two: apply (only after his yes)

1. **Match.** The batch id and SHA-256 in his choices fit the batch, and it has
   not been applied before. An applied batch is never run again.
2. **Quiet.** Close Anki. Pause `com.german.recall-autosync` and record that it
   was running. It imports every 15 minutes and would carry a half-finished
   change to the cloud.
3. **Back up.** Take an exact copy of the Anki collection with SQLite's
   `.backup`, and save the cloud rows of every chosen card. Open both copies,
   check integrity and counts, and note their SHA-256. **No verified backup, no
   write.**
4. **Compare.** Each chosen card still has the text he saw, in Anki and in the
   cloud. Read the marks again: if a card was marked for deletion and the mark
   has gone, leave the card out and ask.
5. **Dry run** `tools/anki_revision/anki_apply.py`. The cards to be deleted must
   be exactly the ones he chose, one by one, not just the same number.
6. **Apply** with that backup, that receipt and the typed confirmation.
7. **Check Anki** with `verify_compiled.py`, `anki_validate.py` and
   `anki_lint.py`. Only the chosen cards changed. Every other card and all
   schedules are as before.
8. **Publish, then check the cloud** by reading it back: the same cards, the same
   texts, review history untouched. Never pass `--allow-mass-cleanup` in a weekly
   review; if the importer asks for it, stop.
9. **Settle the marks**, only after step 8. Close them for changed and deleted
   cards. Dismiss them where he kept the card, so it returns to study. Leave
   *Undecided* ones open.
10. **Resume autosync** and confirm that it is running.

If a step fails, stop. Don't run it again blindly: read the receipts and the real
state first, and leave autosync paused until Anki and the cloud agree.

A deleted card can come back with its schedule, because the cloud only hides it.
`anki_restore_snapshot.py` does that from the backup, but it puts the **whole**
library back: later changes are undone and cards added since are removed. Take a
new backup and ask German before using it.

## Receipts

Each batch has its own folder, `$REVIEW/runs/<date>/`:

| Step | Kept |
|---|---|
| Propose | Window, source revision, counts, the batch file, the page, the fact check |
| His answer | The choices file unchanged, and his words with the date |
| Backup | Path, SHA-256, integrity result and counts, for Anki and the cloud |
| Apply | Dry-run receipt, apply receipt, list of deleted cards beside his choices |
| Check | Anki result, cloud result, marks settled, autosync state before and after |
| End | One line in the list of batches: proposed, answered, applied or closed |

## Before the first run

1. **The private folder.** It is gone from both Macs. An older copy exists; its
   page builder, scripts, preferences and list of batches stop at 7 October. Use
   that copy as the start rather than writing them again.
2. **Its place.** It used to sit in a synced Documents folder. Choose one that
   isn't synced or tidied automatically, and add it to the regular backup.
3. **The gap.** What was proposed or applied after 7 October has to be read from
   Anki and the cloud before the first window is set. Don't guess it.
4. **The weekly task** still points to the missing folder. Pause it, or point it
   here once 1 to 3 are done.
5. **Check the exporter.** Match the [deletion review contract](../tools/anki_revision/README.md#deletion-review)
   before showing a batch. Pass the original batch, snapshot and untouched choices together with
   `--delete-review` for both dry run and apply. Never convert old answers
   into approvals for a new file.
