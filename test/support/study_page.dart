import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:house_style/house_style.dart';

import 'package:health_anki_flutter/core/widgets/frame/app_places.dart';
import 'package:health_anki_flutter/core/widgets/frame/main_button.dart';
import 'package:health_anki_flutter/theme/recall_type.dart';

/// Finds and does things on the study page by the words a person sees there.

/// The main button or a part of it, by its word: Show answer, Again, Good.
Finder studyKey(String word) => find.widgetWithText(PadKey, word);

/// Study, Read or Stats, wherever this screen puts the words.
Finder placeWord(String label) => find
    .descendant(of: find.byType(AppPlaces), matching: find.text(label))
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

/// Opens the sheet that asks what is wrong with the card.
Future<void> openFlagSheet(WidgetTester tester) async {
  await tester.tap(await findInStudyMenu(tester, 'Something’s wrong with it'));
  await tester.pumpAndSettle();
}

/// The page's own letters. The test font is far wider, so a check of what fits
/// or what covers what means nothing with it.
Future<void> loadStudyFonts() async {
  await loadRecallFonts();
  final sans = FontLoader('packages/house_style/${HsType.family}');
  for (final weight in ['Regular', 'Medium', 'SemiBold']) {
    sans.addFont(
      rootBundle.load('packages/house_style/fonts/DMSans-$weight.ttf'),
    );
  }
  await sans.load();
}
