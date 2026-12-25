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
- **Unfolded is folded with more room.** One page, the words along the bottom,
  the answer under its question, the key where it was. Reading type is 1.2 times
  as large in one 640 measure; pictures and the line on Stats run wider than the
  words. Unfolding or turning keeps the card, its answer, the search and the
  paragraph at the top of the screen (`keeps_place.dart`). Never two halves here.
- **Two pages only on a laptop,** from 1000 wide: the question left, its answer
  or explainer right, the words at the side.
- **Pages are paper.** A rated card turns over to the left; one he missed turns
  over to the right, among the pages to come; Undo brings the last one back.
  With two pages the sheet turns over the fold with the next question on its
  back. The answer unfolds from a crease. The next page is always live from the
  first frame; what moves over it is a picture (`leaf.dart`, `page_turn.dart`).
- **A page is laid, never faded in.** Everything opened comes from the right as
  a sheet with its own shade, and goes back the way it came, under the finger
  when he swipes back (`paper_route.dart`). Two texts never dissolve into each
  other. Choosing a deck only lifts the list off; nothing else turns.
- **What happens to a card happens to its paper.** A flagged card gets a folded
  corner. A deleted or hidden one is drawn out of the book, and Undo puts it
  back in. Neither turns over like a card he has read.
- **No lonely words.** Questions, answers and deck pages break into lines of
  even length, formulas included (`even_lines.dart`). A paragraph in an
  explainer keeps its last words together.
- **Figures share the page's light.** Their colours keep their names but not
  their glare, and greys are the page's own grey. Only the print is softened,
  never the stored drawing (`figure_ink.dart`).
- **The end of a session is a page with a sentence**, not a score. A drawing
  closes it, one line by two pendulums, different every day. He can take the
  pen, pull it and let go; nothing on the page says so.
- **Read lies open** at the explainer he most likely wants, and every explainer
  opened there ends with the next one.
- **Stats answer one question:** is more of it staying with him? The
  number, a hundred cards and the line are one picture: a finger on the line
  moves all three.
- **Settings is one choice.** How much to remember is the page: its number, the
  line under his thumb and what it costs in cards a day. The rest is quiet.
- **Search finds cards, not records.** A found card is set as on its own page,
  the word he typed standing out, and it leads on to its explainer.
- **A problem has one voice** (`book_problem.dart`): one short sentence and a
  way to try again. Offline says that his cards still work.
- **Card face.** Keep cloze, math, images, and the distinction between the
  answer and its supporting text. Never change the content to fit the design.

`tool/look/shoot OUT_DIR` photographs every page on every shape with invented
cards. Look at the pictures before calling a change done.
