import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:health_anki_flutter/features/review/application/fsrs_engine.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/data/local_review_store.dart';
import 'package:health_anki_flutter/features/review/presentation/screens/study_screen.dart';

import 'support/recall_test_harness.dart';
import 'support/study_page.dart';

enum _Second { sameFrame, otherReason, menu }

class _HeldFlagStore extends LocalReviewStore {
  final release = Completer<void>();
  int submissions = 0;

  @override
  Future<int> enqueueFlag(Map<String, dynamic> entry) async {
    submissions++;
    await release.future;
    return super.enqueueFlag(entry);
  }
}

void main() {
  // The sheet goes as soon as a reason is chosen, and the save runs behind the
  // page. A second touch in that time must not save again or take the page
  // away, and a save that ends must not close what he opened meanwhile.
  for (final (name, second) in [
    ('a second tap in the same frame', _Second.sameFrame),
    ('a second reason while the sheet leaves', _Second.otherReason),
    ('opening the menu while the reason is being saved', _Second.menu),
  ]) {
    testWidgets('$name saves once and leaves the Study route open', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final store = _HeldFlagStore();
      final api = FakeRecallApi([testCard(id: 903)])..failApplyFlag = true;
      final controller = ReviewController(
        api: api,
        engine: FsrsEngine(),
        store: store,
      );
      addTearDown(() {
        if (!store.release.isCompleted) store.release.complete();
        controller.dispose();
      });
      await controller.load();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('Invented parent route')),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: StudyScreen(controller: controller, nativeIos: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openFlagSheet(tester);

      final wrong = tester.getCenter(find.text('The answer is wrong'));
      final confusing = tester.getCenter(find.text('It’s confusing'));
      await tester.tapAt(wrong);
      if (second == _Second.sameFrame) await tester.tapAt(wrong);
      await tester.pump();
      switch (second) {
        case _Second.sameFrame:
          break;
        case _Second.otherReason:
          await tester.tapAt(confusing);
        case _Second.menu:
          await tester.pumpAndSettle();
          await openStudyMenu(tester);
      }
      await tester.pump();
      expect(store.submissions, 1);
      expect(find.text('Flagged for the weekly review'), findsNothing);

      store.release.complete();
      await tester.pumpAndSettle();
      expect(find.byType(StudyScreen), findsOneWidget);
      expect(navigator.currentState!.canPop(), isTrue);
      if (second == _Second.menu) {
        expect(find.text('Something’s wrong with it'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(find.text('It’s confusing'), findsNothing);
      expect(find.text('Something’s wrong with it'), findsNothing);
      expect(store.submissions, 1);
      expect(find.text('Flagged for the weekly review'), findsOneWidget);
      final flags = await store.flagOutbox();
      expect(flags, hasLength(1));
      expect(flags.single['reason'], 'wrong');
      expect(controller.state.current?.id, 903);
      expect(controller.state.reviewedThisSession, 0);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });
  }
}
