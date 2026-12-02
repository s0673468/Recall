# Recall learning-material golden standard

Version: 2026-12-02 (v4: graded use over recitation, the app's exact shapes, figures with a job).
Applies to every flashcard, concept primer (reading page) and figure in Recall.

## Division of labour

The card is one question and one short answer the learner can say out loud; it is what gets graded.
The reading page for the card's concept holds everything else: the derivation, the formula
breakdown, the graph, the comparison with neighbours, more examples. The figure shows the one thing
words do badly: a shape, a flow, a quantity to scale. When in doubt, move it off the card and onto
the page.

## What the learner's own record says (2,713 reviews on 546 cards, to 2026-12-02)

| Finding | Number | Rule it drives |
| --- | --- | --- |
| A bare formula as the answer fails most | 14.5% Again, against 3.1% for a worded answer | Formula ladder (rule 5) |
| Long formulas fail whatever surrounds them | over about 25 LaTeX characters: 15-17% Again; shorter: 6% | A long formula is never the graded answer |
| "State the rule" fails; "compute this" does not | 21.0% against 8.4% | Graded use (rule 6) |
| Scenario and why/how fronts are the most durable | 2.2% and 6.5% Again, against 10.6% for "what is" | Every cluster has a why card and a use card |
| Length costs time, not recall | +0.44 s per back word, +0.74 s per front word; 40+ word backs take 50 s against 23 s | Budgets (rule 4) |
| Look-alike siblings interfere | Again rises from 3.3% to 14.8% as the nearest sibling's front gets more similar | Interference (rule 10) |
| Rewording cards he already knew hurt while it lasted | the same 90 cards went 7.3% to 18.8% Again during the August rewrite | Continuity (rule 11) |
| A fix that only adds words to the back does not work | seven cards were flagged again after such a fix | A repair changes the cue or the target |
| First sight is the hard moment | 16.1% Again on a first review, 31% for formulas | New cards start with the worded meaning |
| The app shows the answer line only for an exact shape | 792 of 1,715 backs qualified; the rest drew as one grey block | Shape (rule 3) |

Only about 520 cards have ever been reviewed, so these are pointers with wide error bars, not laws.
The earlier table that tied failures to back length did not reproduce: for worded answers the Again
rate is flat at about 3% from 5 to 40 words.

## What belongs in Recall

Keep knowledge that is useful across future decisions, frequently applied, a prerequisite for
other learning, easily confused, or expensive to reconstruct. Prefer durable mechanisms and
decision rules over trivia. A volatile fact belongs only when its current value is itself useful;
otherwise turn it into the stable principle behind the fact.

Understand before memorizing. A card must make sense from its answer and its concept primer. Do
not preserve a polished sentence whose meaning is unclear, false, or unsupported.

Pitch at two levels. Machine-learning theory assumes a reader who knows model internals: never
start at "what is an embedding". Systems basics (processes, networking, storage, permissions,
databases) assume a capable beginner: start from zero and build with programming analogies.

## Review streams

Machine learning, mathematics, and the other core technical decks belong to the normal automatic
review stream. Optional curricula belong under the `Opt-in::` deck root and enter a session only
when the learner opens that deck explicitly. Use names such as `Opt-in::Portuguese` and
`Opt-in::Russian Revolution`; do not suspend these cards or alter their FSRS history. The existing
top-level `Portuguese` and `Experimental::` decks are treated as opt-in for compatibility until
they are renamed.

## Flashcard rules

1. **One gradeable retrieval target.** The learner must know what a correct answer contains. A
   multi-step calculation may remain one card when the steps form one skill; a bundle of
   independent facts must split. No "which three" enumerations and no slogan with a blank in it.
2. **A cue that points at one answer.** The front names the topic first and asks for exactly one
   thing. State the domain, convention, units, direction or paper when the answer depends on it.
   Do not leak the answer through a synonym or a formula fragment, and do not narrow the question
   into a corner case to make it unique.
3. **Shape: answer line, one anchor line, stop.** The back is exactly `<b>ANSWER</b><br>ANCHOR`,
   or one formula alone on the first line, then `<br>`, then the anchor. Nothing before the `<b>`,
   nothing between `</b>` and `<br>` (a full stop goes inside the bold), one bold pair, no bold in
   the anchor, no list. The app draws the answer line large and the anchor small only for this
   exact shape; anything else is drawn as one grey block.
4. **Budget and voice.** Front: about 15 words (a scenario may take 30). Answer line: at most
   about 12 words. Whole back: 15-25 words, ceiling 35, hard limit 45, not counting formula
   symbols. Write spoken English, the way one explains at a whiteboard: no em-dash chains, bracket
   stacks, telegraphic noun piles or hedge stacks. A condition appears only when it changes what
   counts as correct.
5. **Formula ladder.** A formula is learned in this order, one card per rung, and only the rungs
   that earn their place: (a) what it says in words; (b) compute it once with small numbers;
   (c) what happens when one term changes, or which piece does what; (d) write it out, only when it
   is short (about 25 LaTeX characters, six symbols) and worth knowing by heart. A longer formula
   is never the graded answer: ask for one term, a limit case or the effect of a change, and leave
   the full form to the page. A formula answer always carries an anchor that says what it means.
6. **Graded use over recitation.** Prefer a front that makes the learner use the idea (a small
   computation, a diagnosis, a choice between two options, a "what breaks if") over one that asks
   him to state it. A cluster of four or more cards holds at least one why card and one use card;
   aim for a third of the cluster. A ladder of same-shape drills stops at three.
7. **The anchor earns its line.** One line of at most about 20 words that adds a number, a concrete
   instance, a cause or a picture. It opens with one of four labels in italics: `<i>Why:</i>` (the
   cause chain), `<i>e.g.</i>` (one instance, ideally with a real number), `<i>Check:</i>` (a tiny
   sanity check or limit case), `<i>Picture:</i>` (a vivid image). Two more for special cases:
   `<i>Also:</i>` (an accepted alternative on a language card) and `<i>Hook:</i>` (a mnemonic, only
   for an arbitrary fact that has no reason). Never restate the answer, never print a sibling
   card's answer, never the same anchor on two siblings.
8. **Truth with scope.** Label definitions, theorems, heuristics, empirical findings, and design
   conventions accurately. Preserve qualifications. Mathematical cards state dimensions,
   assumptions, signs, and domains whenever omitting them changes the result.
9. **Currentness and provenance.** Classify each claim as durable, time-bound, or disputed.
   Fact-check time-bound and disputed claims against current primary sources. Keep source URLs and
   access dates in the review manifest. A time-bound claim says "(as of YYYY)" on the study face
   and carries the `volatile` tag.
10. **Control interference.** Confusable twins (F1 and F-beta, eigenvalue and eigenvector, Type I
    and Type II) get fronts whose first words already differ, different anchors, and one contrast
    card that asks for the difference. Mirror pairs that test the same thing from two sides merge
    into one. Never keep half of a pair. Two cards that can be answered with the same sentence are
    one card.
11. **Preserve learning continuity.** A card the learner has studied and answers reliably (three
    or more reviews, no recent Again, not slow) keeps its words: front and answer stay; only the
    markup may change to reach the shape in rule 3, and an anchor may be added. A studied card in
    trouble (a fifth or more of its reviews Again, two or more lapses, a median of 45 seconds or
    more, or an open flag) is diagnosed and repaired: change the cue or the target, never just add
    words. An unseen card may be reworked freely. Edit before deleting. Delete only an exact
    semantic duplicate, a false or obsolete low-value claim, or an orphan whose useful target is
    covered elsewhere. Record the reason and the replacement coverage.
12. **Cluster size.** A concept holds four to twelve cards: what it is, why it works or matters,
    its main number or formula in use, its nearest neighbour, how it fails. More than twelve is a
    reason to trim duplicates and drills or to split the concept. Every card has exactly one home
    concept, and every concept with cards has a reading page.
13. **Language cards.** Use English except for the Portuguese being produced or analysed. The
    decision is the target: the front sets a small scene and the learner chooses the tense, mood
    or word; do not name the form when choosing it is the skill. At least half of a cluster is
    whole-sentence production. At most two form drills per paradigm. Answers are speech-first
    Brazilian Portuguese (`a gente`, `tem` for "there is"), with the written form or an accepted
    alternative on the `Also:` line.
14. **Formatting the app can draw.** Tags on a card: `<b>`, `<i>`, `<br>`, `<code>`, plain, no
    attributes. Maths in `\( ... \)` or `\[ ... \]`, never `$`. Use `aligned` (not `align`),
    `\big(` (not `\left(`), `\mid` (not `\middle`), `\text{}`. Type symbols as characters (→ ≤ ≈ −
    ×) or in maths; of the named entities only `&lt; &gt; &amp; &nbsp; &times; &divide;` and the
    quote and dash set are decoded. No `<sub>`/`<sup>`, no lists, no tables, no comments.
15. **Self-contained grading.** The back must let the learner decide whether the attempted answer
    was correct. Do not rely on an unstated external diagram, prior card order, or an answer such
    as "it depends" without the controlling condition.

## Cluster and gap-fill rules

- Review every existing card before adding to its cluster, and search the whole catalogue for a
  twin before adding a card.
- Basics first: a cluster with advanced cards but no plain "what is it" card gets the basic one.
- Add only high-value missing retrievals. Do not add a synonym, a second wording of the same fact,
  or a detail better looked up. The learner's queue is long: a new card must be something he will
  use, and a pass should remove about as many weak cards as it adds.
- A card distilled from a chat reading page carries `page::<page id>`, which links its "Read
  explanation" to that page.

## Primer rules

A primer is the explanatory layer behind the cards. It must be accurate, current, readable without
other cards, and aligned with the cluster's vocabulary and conventions.

- **Read once, find things fast.** A page is a sequence of sections, each opened by a paragraph
  that starts with a bold label and a full stop (`<b>In short.</b> ...`). The labels, in this
  order, each at most once: `In short.` (required), `Picture it.`, `How it works.`, `The formula.`,
  `Worked example.`, `Compare.`, `Watch out.` (required), `Where you'll meet it.` One of
  `Picture it.` / `How it works.` is required. The apps turn these labels into headings and a
  contents row, so the spelling is exact. Use the sections the topic needs, not all eight by habit.
- **Budget.** 350-650 words (up to 900 for a concept with 15 or more cards). One idea per
  paragraph, two or three sentences, at most about 70 words. Every paragraph must survive the
  delete test: if removing it loses nothing a card needs and nothing that makes the idea click, it
  goes. Every term is defined the first time it appears. At most two lists, six items each.
- **Derivable, not pasted.** Every card answer in the cluster can be found or worked out from the
  page, in the same notation and vocabulary. The page explains; it does not copy card sentences,
  and it never mentions cards, decks, chats or the course.
- **One running example.** Pick one concrete case and carry it through the page: the picture, the
  formula's numbers, the worked example and the figure all use it. `Worked example.` runs real
  numbers all the way through, every number checked. Maths pages show every step; pages on model
  internals the learner already knows keep the steps short and spend the words on the mechanism.
  A second example is welcome when it looks different on the surface.
- **`Picture it.` maps and limits.** An analogy says what stands for what, and one clause on where
  it stops being true. Programming and systems pictures work best. Sibling pages do not reuse one
  picture.
- **`The formula.`** Display maths, then the symbol list right beside it (one item per symbol),
  then one sentence on what it says as a whole. At most three formulas on a page.
- **`Compare.`** Only genuinely confusable neighbours, two to four of them: what differs and when
  to pick which. Not a list of related pages.
- **`Watch out.`** The classic mistake and the limit of the idea.
- **Bytes the app needs.** Tags: `<b> <i> <u> <code> <ul> <ol> <li> <br>`, plain. Paragraphs are
  separated by a newline, `<br><br>`, a newline: the newlines make the visible gap. No space inside
  a label's bold. On a page write `\lt` and `\gt` inside maths and `} }` instead of `}}`.
- A current paper or product-specific claim needs a date and primary-source provenance in the
  review manifest. Stable concepts should not be cluttered with citations on the reading face.

## Figure rules

- **Every figure has a job you can say in one sentence**: a real curve where a function matters,
  geometry, a flow with its steps, a side-by-side for a comparison, the worked number drawn to
  scale. Cover test: with the text hidden the figure still says its one thing; with the figure
  hidden the page loses something. A figure that fails either way is removed or redrawn. A
  decorative or misleading figure is worse than none.
- **How many.** One top figure, plus up to three inline, each placed right after the paragraph
  that sets it up. Most pages need the top figure and one more. No two figures on a page, and no
  two sibling pages, show the same drawing.
- **Same example, same notation.** Figures use the page's running example, its numbers and its
  symbols. Curves and points are computed from the actual function, not sketched.
- **Readable on a phone.** The 600 by 360 canvas is shown about 330 pixels wide, so a size-20 label
  is 11 pixels tall. Words are size 22-24 (never under 20), tick numbers 18-20, about ten labels at
  most, none overlapping or leaving the canvas. Short labels; explanation belongs in the body.
- **What the app's engine draws.** `<svg viewBox="0 0 600 360" font-family="sans-serif">`, no
  background. Every text and shape has an explicit `fill`, every line a `stroke`; colours only
  `#D6D2DC` `#8A8595` `#A78BFA` `#6EE7B7` `#FBBF24`. Arrowheads are polygons. No `<marker>`,
  `<style>`, `class`, `style=`, `currentColor`, `dominant-baseline`, `baseline-shift`,
  `letter-spacing`, `font-style`. Sub- and superscripts use `<tspan dy>`.
- **Check it the way it is seen.** Render with the app's own engine at phone width and look at it
  before publishing.

## Review score

Score each card from 1 to 5 before and after:

- **5:** valuable, unambiguous, atomic/gradeable, accurate with necessary scope, understandable on
  the first reading, efficient, and distinct within its cluster.
- **4:** safe, useful, and readable; only minor wording or optional-context improvements remain.
- **3:** learnable but ambiguous, bundled, redundant, weakly scoped, or weakly sourced.
- **2:** materially confusing, obsolete, misleading, or testing the wrong target.
- **1:** false, ungradeable, exact duplicate, or not worth retaining.

Only cards scoring 4 or 5 may remain after the pass. A `keep` record must preserve the original
front and back exactly.

Preserve an accepted voice when it meets these rules. For example, an accepted answer such as
"A cache keeps a nearby copy so repeat reads can be faster" stays unchanged during a tag repair.
Replacing it with "Caching optimizes data-access performance" would be an unrequested style
change, not part of the technical repair. An authorized semantic pass may revise wording when
it fixes a concrete clarity or correctness problem.

## Revision and gardening rules

- Classify every edit or split as `revision_kind: wording` or `material`. Material means the
  expected retrieval, factual content, scope, assumption, answer boundary, or grading decision
  changed. Spelling, grammar, markup, a new anchor and equally precise phrasing are wording changes.
- Publish one canonical UTC `revision_at` for a batch containing material changes. Previously
  studied material edits receive the corresponding `content_revalidate::<timestamp>` marker;
  wording edits do not advance it. A later Hard, Good, or Easy review acknowledges that revision.
  Again leaves it pending. Never reset FSRS history to force a rereview.
- Routine gardening runs in bounded batches of 20-40 cards. Open learner flags come first. Fill the
  rest only from mature evidence: a high Again rate after at least five reviews, repeated lapses,
  consistently slow answers (the best early warning of a flag), failed post-edit validation, or a
  due `volatile` source check.
- A gardening signal is a reason to inspect, not permission to rewrite. Apply the same truth,
  deduplication, concept-ownership, source, backup, and exact-readback gates as a large semantic
  pass.
- After a whole-library pass, tag it and compare Again rate and answer time on the changed cards
  after 30 days before trusting its rules.

## Evidence basis

- The learner's own review log (table above); analysis of 2026-12-02.
- SuperMemo, "Twenty rules of formulating knowledge": minimum information, unambiguous wording,
  interference control, examples, and understanding before memorization.
  https://www.supermemo.com/en/blog/twenty-rules-of-formulating-knowledge
- Butler (2010), repeated testing and transfer. DOI: 10.1037/a0019902.
- Butler, Godbole & Marsh (2013), explanation feedback helps transfer more than repeat recall.
  DOI: 10.1037/a0031026.
- Butler et al. (2017), retrieval with varied examples and transfer. DOI: 10.1037/xap0000142.
- Pan & Rickard (2018), transfer of test-enhanced learning, meta-analysis. DOI: 10.1037/bul0000151.
- Agarwal (2019), higher-order retrieval practice. DOI: 10.1037/edu0000282.
- Hinze & Wiley (2011), fill-in-the-blank practice and weak transfer. DOI: 10.1080/09658211.2011.560121.
- Mayer, "Multimedia Learning" (3rd ed., 2020): coherence, signalling, spatial contiguity.
  DOI: 10.1017/9781316941355.
- Matuschak & Nielsen (2019), "How can we develop transformative tools for thought?" (the
  mnemonic medium). https://numinous.productions/ttft/
- Higham, Fastrich, Potts, Murayama, Pickering & Hadwin (2023), "Spaced retrieval practice: can
  restudying trump retrieval?" Educational Psychology Review 35, 98. DOI: 10.1007/s10648-023-09809-2.
