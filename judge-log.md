# Judge log

## 2026-11-29 20:24 UTC | moment 5 (vision/brief) | judges: Claude Fable
Family style for Recall and Track (house style for future apps). Vision: Recall's layout wearing Track's type.
- Type and geometry: DM Sans bundled everywhere (400/500/600, letter-spacing 0, tabular figures); title 24, section 18, body 16, caption 12, big numeral 56. Radius 16 panels / 12 controls / 8 chips; page margin 20; 4 grid (4–32).
- Chrome and selection: Track-style bottom bar (sand-wash pill `#2F2E2A`, sand icon and label, weight never changes); header title left, at most two icon actions, Settings always a gear. One selected look: sand wash + 1.5 dp sand outline, no tick; solid sand only for the one main action.
- Voice: "Sat 24 Oct", "18–24 Oct", "07:15", "7h 52m", "45m", "11,113"; no ISO dates; missing is never 0.
- Icons: sand letter with full stop ("R.", "T.") in DM Sans SemiBold on flat charcoal `#181A1C`; same outlines as the monochrome layer. Sleep-stage colours kept as they are, used as marks only (no coloured stage text).
- Signatures: charcoal + one sand; DM Sans sentence case with one big numeral; one panel then ruled rows; sand wash = selected; letter icon and plain voice. Never: second accent or decoration; shouting (uppercase, badges); shrink/clip to fit or sand as status.
- Reference: Recall Stats first screen. Worst offender: Track Log. Next: values file and kit bar/header/selected state, then repaint Track Log as the proof screen. Full text: family-style brief, "Fable style direction (moment 5)".

## 2026-11-29 20:31 UTC | moment 1 (step-1 spec check) | judges: Claude Fable
ACCEPT WITH CHANGES on the family style sheet (house-style STYLE.md + tokens.json, PR #1).
- Kept: rail from 600 dp (Fold stays on the rail), wide 32 margin from 840; one peach for attention and problems, words say which; disabled text #92979A (lowest pair 4.61:1).
- Changed: sand never in data marks; chart series blue-grey/teal/peach, max three; score fair = dim teal #6F857A (marks only); missing = hollow outline; scrim as black at 70%.
- Switch on = sand-wash track + sand outline + sand thumb (no solid sand); slider 2 dp sand line; disabled main button = raised + disabled text; destructive = peach outlined label + dialog.
- Added component rules: field, sheet, dialog, snackbar, rules inset in panels, charts (≤4 gridlines, square bars, 2 dp lines, no area fill), progress bar 4 dp.

## 2026-11-30 08:00 UTC | moment 2 (phone note, build 1) | judges: claude-fable
Recall 1.1.0 (2020) — note from Fable

hold: No

Direction: Recall now wears the family look: charcoal, one sand colour, the same bottom bar as Track, and the new matching R./T. icons. It is calmer than 1.0.9 and nothing in the pictures looks broken.

Element by element:
- Study: the best screen. One sand button ("Show answer"), then four ratings with the wait under each (10m, 10d, 20d, 1mo). Four small icons in the header is two too many.
- Stats: opens on the 91% panel with Activity already open. Right call. Large numbers have no comma ("11113", "1915").
- Decks and Read: clean ruled rows, one main button each.
- Card search and offline pictures: both work. A picture sits tight under the answer text.
- Settings: plain, but talks like a machine in places ("America/Sao_Paulo (UTC-03:00)", "workload ×1.0").

Proposals:
1. Move like and dislike into the "..." menu; the Study header keeps undo and the menu.
2. Write large numbers the family way: "11,113".
3. Settings in everyday words: "resets at midnight, São Paulo time".
4. Give card pictures a little air above.

Cut from this build: the reminder still shows a general line, not "N cards due". That returns in a later build.

Try on the phone:
1. On the home screen, put Recall next to Track. Check both icons are a sand letter with a full stop on charcoal ("R." and "T."), same size and weight.
2. Open Recall, Study tab. Tap "Show answer". Check each of the four buttons shows a wait time under its name. Tap "Good", check the next card appears, then tap the undo arrow and check the first card comes back.
3. Tap "..." at the top right. Check the sheet lists Session options, Flag card and Settings, then tap Cancel.
4. Tap Stats. Check the big percentage and the Activity grid are both visible without opening anything.
5. Turn on airplane mode. Tap Decks, then "Search cards", type a word from a card you know. Check results appear and a card opens; if it has a picture, check the picture shows. Turn airplane mode off.

## 2026-11-30 13:04 UTC | moment 2 (phone note, build 2, 1.1.0+2021) | judges: claude-opus-5.5-medium

hold: No

Direction: a quiet follow-up to this morning's 2020. Recall looks the same; the work this time is underneath and in how it talks to Track.

Element by element:
- Track link: tapping "Track" on the Stats screen used to do nothing when Track could not open. Now it says "Could not open Track." instead of failing silently.
- Inside: unused code and an unused package were removed, so the app is a little lighter. Nothing you can see changes.
- Everything else (Study, Stats, Decks, Read, Settings, offline search and pictures) is unchanged from 2020.

Proposals (not in this build):
1. Fable's build-1 ideas are still open: like/dislike into the "..." menu, "11,113" with a comma, Settings in everyday words, a little air above card pictures.
2. Build 3 (tomorrow) brings back the "N cards due" reminder.

Cut from this build: the "N cards due" reminder is still the general line; it returns in build 3.

Try on the phone:
1. Open Recall, tap Stats, then the "Track" pill under the counts. Check Track opens.
2. From Track's Today screen, tap the Recall row. Check Recall opens on Study.
3. Review two cards, then close and reopen Recall. Check your counts carried over.

Checked before sending: emulator run on the M3: installs over 2020 with the same signing key and keeps its files, starts with no crash, and the real server answers sign-in. Steps that need your account were not run there.
