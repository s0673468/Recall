# Recall learning-material golden standard

Version: 2026-12-18 (v5: plain-English voice, low cognitive friction, real punchline up front, breathable explainers).
Applies to every flashcard, concept primer (reading page), and figure in Recall.

## Core voice and philosophy

Write like a smart friend explaining an idea across a coffee table, not like a compressed textbook or a dense lecture slide. Clarity beats cleverness. Everyday words come first; technical terms appear only when they earn their keep and are introduced gently.

A short card that packs four math symbols and three clauses into one line is *not* simple — it is dense. Remove algebraic disguises, stacked qualifiers, and jargon piles so the learner spends their mental energy on the real concept, not decoding the prompt.

## Division of labour

The card is one question and one short, spoken-English answer you can say out loud; it is what gets graded.
The reading page for the card's concept holds everything else: the full intuition, the step-by-step worked example, the formula breakdown, the comparison with neighbours, and the edge cases. The figure shows the one thing words do badly: a shape, a flow, or a quantity to scale. When in doubt, move detail off the card and onto the reading page.

## What the learner's own record says

Evidence from German's review log (2,713 reviews on 546 cards through 2026-12-02, plus the 2026-12-18 session audit):

| Finding | Signal | Rule it drives |
| --- | --- | --- |
| A bare formula as the answer fails most | 14.5% Again, against 3.1% for a worded answer | Intuition and knobs before formulas (rule 5) |
| Long formulas fail whatever surrounds them | Over ~25 LaTeX chars: 15–17% Again; shorter: 6% | Never grade a long formula from scratch |
| "State the rule" fails; "use it" sticks | 21.0% Again vs 8.4% | Graded use with clean round numbers (rule 6) |
| Scenario and why/how fronts are most durable | 2.2% and 6.5% Again vs 10.6% for "what is" | Lead with concrete scenes, why, and how |
| Symbol-heavy mental algebra stalls reviews | Dense math prompts took 90–300 s and lapsed | Plain English + round numbers (rule 4) |
| Look-alike twins cause heavy interference | Again jumps 3.3% → 14.8% (up to 47% on exact-number twins) | Break twin collisions hard (rule 10) |
| Rewording smooth, well-known cards hurts | 90 reliable cards jumped 7.3% → 18.8% Again after rewrites | Protect smooth cards; fix struggling or dense ones (rule 11) |
| Adding words to a weak back never fixes it | Seven cards were re-flagged after back-only padding | Repair the cue or the target, not the word count |
| First sight is the hardest moment | 16.1% Again on first review, 31% for formulas | Start with plain-English meaning |
| The app draws big answer + small anchor only for an exact shape | Non-conforming backs draw as one grey block | Exact card shape (rule 3) |

## What belongs in Recall

Keep knowledge that is useful across future decisions, frequently applied, a prerequisite for other learning, easily confused, or expensive to reconstruct. Prefer durable mechanisms, mental models, and decision rules over trivia or arbitrary sign conventions. A volatile fact belongs only when its current value is itself useful; otherwise turn it into the stable principle behind the fact.

Understand before memorizing. A card must make sense from its answer and its reading page alone. Never preserve a dense or polished sentence whose meaning is unclear, circular, incomplete, or unsupported.

Pitch at two levels:
- **Machine learning and maths:** assume a sharp reader who knows the big picture of neural nets and transformers, but explain each mechanism in plain human language without unnecessary formality.
- **Systems basics** (processes, networking, storage, permissions, databases): assume a capable beginner; start from zero and build with concrete programming and real-world analogies.

## Review streams

Machine learning, mathematics, and core technical decks belong to the normal automatic review stream. Optional curricula belong under `Opt-in::` and enter a session only when the learner opens that deck explicitly (e.g. `Opt-in::Portuguese`, `Opt-in::Russian Revolution`). Never suspend opt-in cards or alter their FSRS history. Existing top-level `Portuguese` and `Experimental::` decks are treated as opt-in for compatibility.

## Flashcard rules

1. **One clear, gradeable target — no yes/no coin flips.** The learner must know immediately what counts as right. Split bundles of independent facts; avoid "which three" enumerations and slogans with blanks. Never frame a front as a yes/no question ("Can X do Y?") when the back grades *why* — ask "Why can't X do Y?" directly.
2. **Open the right mental drawer on word one.** Start the front with the exact topic or lens that points straight to the answer (e.g. `Token surprisal:` instead of `Supervised learning:` when asking for `−log₂ p`). Ask for one specific thing, state any needed convention or scope, and never make the learner guess which optional symbols (`γ`, `β`, `ε`) the back expects. Never leak the answer via a synonym or formula fragment.
3. **Exact app shape: answer line, one anchor line, stop.** The back must be `<b>ANSWER</b><br>ANCHOR`, or one short formula alone on line 1, then `<br>`, then the anchor. Nothing before `<b>`, nothing between `</b>` and `<br>` (punctuation goes inside `<b>...</b>`), one bold pair, no bold in the anchor, no lists. Both the Android app and Recall Hub render the big primary answer and smaller anchor *only* for this exact shape.
4. **Low density, plain voice, clean numbers.**
   - **Budgets:** Front ~12–18 words (up to 30 for a concrete scene). Bold answer line: ~6–14 words. Whole back: 15–30 words (ceiling 38, hard limit 45, excluding formula symbols).
   - **Voice:** Natural spoken English — the way you'd explain it aloud to a smart friend. No stacked em-dashes, nested parentheticals, telegraphic noun piles, or hedge chains.
   - **Put the real punchline in the bold answer:** never leave the defining condition (like "from its original starting weights" in the Lottery Ticket Hypothesis) hidden down in the anchor.
   - **No circular answers:** state the real mechanism ("independent rounding errors cancel, growing like √N"), not a restatement of the prompt ("networks are noise-tolerant").
   - **Clean round numbers over algebra disguises:** use mental-math-friendly numbers (`2.0` and `3.0`, `10` and `100`) and plain words ("halves the reducible gap") instead of burying the setup inside `100^α = 2` and awkward decimals (`1.8` and `3.4`).
5. **Intuition and knobs over bare formula recall.** Learn a formula only through the rungs that earn their place:
   - (a) what it means in plain words;
   - (b) what each knob/term does or what breaks if you remove it;
   - (c) a quick clean-number check;
   - (d) writing the formula itself *only* when it is short (≤ ~25 LaTeX characters, ≤ 6 symbols) and genuinely worth knowing by heart.
   Never grade a long formula from scratch. Whenever a formula appears on the back, the anchor must explain what it means in plain English.
6. **Graded use over recitation.** Prefer fronts that make the learner *use* the idea (a tiny clean calculation, a diagnosis, a choice between two options, or a "what breaks if") over reciting a textbook definition. A cluster of four or more cards holds at least one *why* card and one *use* card. Cap same-shape drills at three.
7. **The anchor earns its line.** One clear line (at most ~22 words) that makes the answer click with a cause, a concrete number, a sanity check, or a vivid image. Open with one italic label:
   - `<i>Why:</i>` (the cause or mechanism)
   - `<i>e.g.</i>` (one concrete instance, ideally with clean numbers)
   - `<i>Check:</i>` (a quick sanity check or limit case)
   - `<i>Picture:</i>` (a memorable visual image)
   - Special cases: `<i>Also:</i>` (accepted alternative on a language card) and `<i>Hook:</i>` (mnemonic only for an arbitrary fact with no underlying reason).
   Never restate the bold answer, never spoil a sibling card's answer, and never paste the same anchor onto two siblings.
8. **Truth with honest scope.** Label definitions, theorems, heuristics, empirical findings, and conventions accurately. Cut fragile convention trivia (such as which corner holds a minus sign when row vs column layout flips it) — either delete it or test the 3-second sanity check that derives it.
9. **Currentness and provenance.** Classify claims as durable, time-bound, or disputed. Fact-check time-bound claims against current primary sources; mark them `(as of YYYY)` on the front and tag them `volatile`.
10. **Break look-alike twin interference.** Confusable twins (good vs bad answer in GRPO clipping, F1 vs F-beta, Type I vs Type II, Precision vs Recall) must use *different* opening words, *different* numbers, *different* anchors, and visibly distinct setups — never identical numbers (`ε = 0.2, ρ = 1.5`) with opposite answers. Merge mirror pairs that test the same fact from two sides, and never keep two cards that share the same answer sentence.
11. **Smart continuity.**
    - **Protect smooth, well-known cards:** if the learner answers a card cleanly and quickly (3+ reviews, no recent Again or Hard, median < 45 s, and the card is clear and accurate), keep its front and answer intact.
    - **Fix struggling, slow, or dense cards boldly:** if a card has ≥ 20% Again, ≥ 2 lapses, repeated Hard ratings, median ≥ 45 s, an open flag, a missing punchline/accuracy bug, twin interference, or dense symbol soup that stalls review, rewrite the cue or target cleanly rather than padding the back.
    - **Unseen cards** may be reworked freely.
    - **Delete** only exact semantic duplicates, false/obsolete low-value claims, fragile convention trivia, or orphans covered cleanly elsewhere. Record the reason and replacement coverage. This says what to *propose*: no card is deleted before German has seen it and said yes, with a verified backup taken first.
12. **Cluster size.** Aim for 4–12 cards per concept: what it is, why it matters, its main idea in use, its closest neighbour, and how it fails. Over 12 cards is a signal to trim trivia, duplicates, and redundant drills or split the concept. Every card has one home concept (`node::*`) with a matching reading page.
13. **Language cards.** Use English except for the Portuguese being produced or analysed. Test the *decision* with a small scene; do not name the tense/mood when choosing it is the skill. At least half of a cluster is whole-sentence production. Use speech-first Brazilian Portuguese (`a gente`, `tem` for "there is"), with written forms or alternatives on the `<i>Also:</i>` line.
14. **Formatting both apps can draw.** Allowed tags on a card: `<b>`, `<i>`, `<br>`, `<code>` — plain, no attributes. Maths in `\( ... \)` or `\[ ... \]`, never `$`. Use `aligned` (not `align`), `\big(` (not `\left(`), `\mid` (not `\middle`), `\text{}`. Type common symbols as Unicode (`→ ≤ ≈ − ×`) or in maths; only `&lt; &gt; &amp; &nbsp; &times; &divide;` and standard quote/dash entities decode reliably. No `<sub>`/`<sup>`, lists, tables, or HTML comments.
15. **Self-contained grading.** The back must let the learner judge their answer on the spot without an external diagram, prior card order, or a vague "it depends" missing its deciding condition.

## Cluster and gap-fill rules

- Read every existing card in a concept before adding to it, and check the full catalogue for twins before adding a card.
- Basics first: never leave an advanced cluster without a plain "what is it" card.
- Add only high-value missing retrievals; avoid synonyms or details better looked up.
- Cards distilled from a chat reading page carry `page::<page id>`.

## Primer (reading page) rules

A reading page is the calm, friendly explanation behind a concept's cards. Reading it should feel like a clear 2-minute conversation with a sharp friend — never like wading through dense academic prose.

- **Accessible, breathable voice.**
  - Lead `<b>In short.</b>` with one plain-English sentence that clicks on the very first read — never stack two or three parenthetical clauses or historical side-notes into sentence one.
  - One idea per sentence; one idea per paragraph. Keep paragraphs short and airy: **2–3 crisp sentences (~35–60 words max)** so they scan effortlessly on a phone screen.
  - Introduce one new term at a time, immediately followed by plain words for what it actually does.
  - Cut filler and academic throat-clearing, but *never* compress two thoughts into one knotty sentence just to shave five words. Breathing room beats density.
- **Exact section headings (required by both apps).** Open each section with a bold label ending in a full stop (`<b>In short.</b> ...`), in this order, each at most once:
  `In short.` (required), `Picture it.`, `How it works.`, `The formula.`, `Worked example.`, `Compare.`, `Watch out.` (required), `Where you'll meet it.`
  At least one of `Picture it.` or `How it works.` is required. Use only the sections the topic actually benefits from — not all eight by habit. Exact spelling matters because both apps parse these labels into headings and a contents row.
- **Word budget.** Aim for 300–550 words (up to 750 for large concepts with 12+ cards). Every paragraph must earn its spot: if deleting it loses nothing a card needs and nothing that makes the idea click, cut it. At most two short lists, six items max each.
- **Derivable, not pasted.** Every card answer in the cluster should follow naturally from the page using the same notation and vocabulary. Explain the idea cleanly; never copy-paste card sentences verbatim, and never mention cards, decks, or chats.
- **Concrete, unhurried examples.** Pick one relatable running example and carry it cleanly through the page. In `Worked example.`, use friendly round numbers and spell out every single step so the reader never has to pause and wonder where a number came from. If the page already has a figure showing specific numbers or symbols, keep the text aligned with that figure.
- **`Picture it.` maps and limits.** Use an everyday or coding analogy: clearly state what maps to what, and add one honest sentence on where the analogy stops being true. Do not reuse the same analogy across sibling pages.
- **`The formula.`** Show the display maths cleanly, explain every symbol right beside it in plain English, then give one plain sentence saying what the whole formula is really doing. At most three formulas per page.
- **`Compare.`** Only genuinely confusable neighbours (2–4 max): state the real difference and when to reach for each.
- **`Watch out.`** Name the classic trap or misconception and the boundary where the idea breaks down.
- **Exact bytes the apps need.** Allowed tags: `<b> <i> <u> <code> <ul> <ol> <li> <br>`, plain (no attributes). Separate paragraphs with a newline, `<br><br>`, and a newline (`\n<br><br>\n`). No trailing space inside a bold label (`<b>In short.</b>`, not `<b>In short. </b>`). Inside maths on reading pages, write `\lt` and `\gt` instead of raw `<`/`>`, and `} }` instead of `}}`.
- Keep current paper or product-specific dates/sources in the review manifest; keep stable concept pages free of citation clutter.

## Figure rules

- **Every figure has one clear job**: a real curve where shape matters, geometry, a flow diagram, a side-by-side comparison, or a worked number drawn to scale. Cover test: the figure says its one thing without the text, and hiding it loses something real.
- **How many.** One top figure plus up to three inline, each placed right after the paragraph that sets it up. No duplicate drawings on one page or across siblings.
- **Same example, same notation.** Figures match the page's running example and symbols. Curves and points are computed from the actual function, not eyeballed.
- **Readable on a phone.** `viewBox="0 0 600 360"`, `font-family="sans-serif"`, no background. Words size 22–24 (never under 20), tick numbers 18–20, at most ~10 short labels with zero overlap or clipping.
- **App SVG subset.** Explicit `fill` on every text/shape, explicit `stroke` on every line; colours only `#D6D2DC` `#8A8595` `#A78BFA` `#6EE7B7` `#FBBF24`. Arrowheads as polygons. No `<marker>`, `<style>`, `class`, `style=`, `currentColor`, `dominant-baseline`, `baseline-shift`, `letter-spacing`, `font-style`. Sub-/superscripts use `<tspan dy>`.
- **Preserve existing figures** during text-only primer rewrites unless explicitly redrawing them, and render any new or edited figure with the app's engine at phone width before publishing.

## Review score

Score each card from 1 to 5 before and after:

- **5:** valuable, plain-spoken, unambiguous, atomic/gradeable, accurate with honest scope, clicks on the first reading, low cognitive friction, and distinct from its siblings.
- **4:** safe, useful, and readable; only minor optional polish remains.
- **3:** learnable, but dense, symbol-heavy, vague, yes/no-framed, circular, bundled, or clashing with a sibling.
- **2:** materially confusing, missing the real punchline, obsolete, misleading, or testing the wrong target.
- **1:** false, ungradeable, exact duplicate, fragile trivia, or not worth retaining.

Only cards scoring 4 or 5 remain after a pass. A `keep` record preserves the original front and back verbatim.

## Revision and gardening rules

- Classify every edit or split as `revision_kind: wording` or `material`. Material means the expected retrieval, factual content, scope, assumption, answer boundary, or grading decision changed. Plain-English rewording, cleaner numbers testing the exact same mental check, markup fixes, and better anchors are `wording` unless the factual target or grading boundary changed.
- Publish one canonical UTC `revision_at` for a batch containing material changes. Previously studied material edits receive `content_revalidate::<timestamp>`; wording edits do not advance it. A later Hard, Good, or Easy review clears it; Again leaves it pending. Never reset FSRS history to force a rereview.
- Routine gardening runs in bounded batches (or larger owner-requested passes) prioritizing open corrective flags, high Again rates, repeated lapses/Hards, slow answers (≥ 45 s), twin interference, and due `volatile` checks.
- Always back up before live writes, run `anki_apply.py` dry-run first, apply with exact backup + dry-run receipt + confirmation, run `verify_compiled.py` / `anki_validate.py` / `anki_lint.py`, sync via `import_to_supabase.py`, and verify exact cloud readback.
- After a large pass, tag it and compare Again rate, Hard rate, and answer time on changed cards after 30 days.

## Evidence basis

- German's own review logs (2026-12-02 whole-library study and 2026-12-18 session audit).
- SuperMemo, "Twenty rules of formulating knowledge" (minimum information, unambiguous wording, interference control, understanding before memorization).
- Butler (2010), Butler, Godbole & Marsh (2013), Butler et al. (2017) — retrieval practice, explanation feedback, and varied examples for transfer.
- Pan & Rickard (2018), Agarwal (2019), Hinze & Wiley (2011) — transfer, higher-order retrieval over fill-in-the-blank.
- Mayer, "Multimedia Learning" (3rd ed., 2020) — coherence, signalling, spatial contiguity.
- Matuschak & Nielsen (2019) — mnemonic medium.
- Higham et al. (2023) — spaced retrieval practice.
