import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';

import 'package:health_anki_flutter/core/widgets/frame/app_frame.dart';
import 'package:health_anki_flutter/core/widgets/frame/main_button.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/presentation/widgets/recall_head.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';

/// Finds and does things on the study page by the words a person sees there.

/// The main button or a part of it, by its word: Show answer, Again, Good.
Finder studyKey(String word) => find.ancestor(
  of: find.text(word),
  matching: find.byWidgetPredicate(
    (widget) => widget is PadKey || widget is HouseMainButton,
  ),
);

/// Study, Read or Stats, wherever this screen puts the words.
Finder placeWord(String label) => find
    .descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is HouseWordsBar || widget is HouseWordsSide,
      ),
      matching: find.text(label),
    )
    .hitTestable();

/// One line of an open sheet, the whole of what a thumb can hit.
Finder sheetLine(String words) => find.widgetWithText(InkWell, words);

/// Any count of cards or reviews. The study page shows none.
final studyCount = find.textContaining(
  RegExp(r'\d+\s*(done|left|due|new|waiting|remaining|reviews?|cards?)\b'),
  skipOffstage: false,
);

/// Every other thing to do with a card or session sits behind "…".
Future<void> openStudyMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
}

/// Opens "…" and brings the line [words] into reach, without choosing it.
Future<Finder> findInStudyMenu(WidgetTester tester, String words) async {
  await openStudyMenu(tester);
  final line = sheetLine(words);
  await tester.ensureVisible(line);
  await tester.pumpAndSettle();
  return line;
}

/// The words and the name around a page, as the app shell puts them there.
Widget inFrame(
  ReviewController controller,
  Widget page, {
  int index = 0,
  ValueChanged<int>? onSelect,
}) => RecallName(
  controller: controller,
  builder: (_, name) => AppFrame(
    name: name,
    labels: const ['Study', 'Read', 'Stats'],
    index: index,
    onSelect: onSelect ?? (_) {},
    child: page,
  ),
);

/// Opens the sheet that asks what is wrong with the card.
Future<void> openFlagSheet(WidgetTester tester) async {
  await tester.tap(await findInStudyMenu(tester, 'Something’s wrong with it'));
  await tester.pumpAndSettle();
}

/// The page's own letters. The test font is far wider, so a check of what fits
/// or what covers what means nothing with it. For `setUpAll`: inside a widget
/// test time stands still, and waiting for a file there can wait for ever.
Future<void> loadStudyFonts() async {
  await loadRecallFonts();
  final sans = FontLoader('packages/house_style/${HsType.family}')
    ..addFont(rootBundle.load('packages/house_style/fonts/DMSans.ttf'));
  await sans.load();
}
