import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:health_anki_flutter/core/widgets/book/book_sheet.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/recall_test_harness.dart';

const _card = ['Like this card', 'Hide it', 'Something’s wrong with it'];
const _rest = ['Choose a deck', 'Review all due cards', 'Refresh', 'Settings'];

void main() {
  setUpAll(loadVisualFonts);

  for (final (name, size) in const [
    ('a phone held sideways', Size(800, 360)),
    ('a phone held upright', Size(360, 800)),
    ('an unfolded phone', Size(884, 790)),
  ]) {
    testWidgets('the whole menu is in sight on $name', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildRecallTheme(RecallPalette.night),
          home: Align(
            alignment: Alignment.topRight,
            child: Builder(
              builder: (button) => IconButton(
                icon: const Icon(Icons.more_horiz),
                onPressed: () async => chosen = await showBookSheet(
                  button,
                  under: button,
                  groups: [
                    for (final group in const [_card, _rest])
                      [for (final label in group) (value: label, label: label)],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      for (final label in [..._card, ..._rest]) {
        final line = tester.getRect(find.text(label));
        expect(line.top, greaterThanOrEqualTo(0), reason: label);
        expect(line.bottom, lessThanOrEqualTo(size.height), reason: label);
      }
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      expect(chosen, 'Settings');
      expect(tester.takeException(), isNull);
    });
  }
}
