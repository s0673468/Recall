# Recall design language

Recall wears the family look of German's apps, "night shore": dark only, one
sand accent, an open page instead of boxes. The shared parts and values come
from the [house style](https://github.com/s0673468/house-style). What is
Recall's own:

- **A set book.** Cards and explainers are set in STIX Two Text; everything
  tapped, scanned or measured is DM Sans. Code is IBM Plex Mono.
- **Study shows the card and nothing else.** No counts, sync lines, forecasts,
  intervals or footers, in any form. The dot after the name is the only status
  light. A problem he has to act on is said in one short sentence.
- **One key, one place.** Show answer becomes the four ratings where it stands,
  with Good under the thumb that opened the answer. Nothing else on the page
  moves. Only that key and the keyboard reveal the answer.
- **Two pages when there is room.** On the unfolded phone and a laptop the
  question lies left and its answer or explainer right. Folding or resizing
  keeps the card, the search and the scroll.
- **Pages are paper.** A rated card turns over to the left; one he missed turns
  over to the right, among the pages to come; Undo brings the last one back.
  With two pages the sheet turns over the fold with the next question on its
  back. The answer unfolds from a crease. The next page is always live from the
  first frame; what moves over it is a picture (`leaf.dart`, `page_turn.dart`).
- **The end of a session is a page with a sentence**, not a score. A drawing
  closes it, one line by two pendulums, different every day.
- **Read lies open** at the explainer he most likely wants, and every explainer
  opened there ends with the next one.
- **Stats answer one question:** is more of it staying with him? The
  number, a hundred cards and the line are one picture: a finger on the line
  moves all three.
- **Card face.** Keep cloze, math, images, and the distinction between the
  answer and its supporting text. Never change the content to fit the design.

`tool/look/shoot OUT_DIR` photographs every page on every shape with invented
cards. Look at the pictures before calling a change done.
