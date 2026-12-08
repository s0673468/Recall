import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/auth/presentation/recall_sign_in_screen.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:house_style/house_style.dart';

class _Controller extends ChangeNotifier implements ReviewController {
  @override
  ReviewState get state => const ReviewState(loading: false);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final (email, password, message) in [
    ('', '', 'Enter your email and password.'),
    ('   ', 'local-only', 'Enter your email.'),
    ('learner@example.invalid', '', 'Enter your password.'),
  ]) {
    testWidgets('empty sign-in announces "$message" and focuses the field', (
      tester,
    ) async {
      final controller = _Controller();
      addTearDown(controller.dispose);
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildHouseTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: RecallSignInScreen(controller: controller),
        ),
      );

      final emailField = find.byKey(const Key('recall_sign_in_email'));
      final passwordField = find.byKey(const Key('recall_sign_in_password'));
      if (email.isNotEmpty) await tester.enterText(emailField, email);
      if (password.isNotEmpty) {
        await tester.enterText(passwordField, password);
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else {
        await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      }
      await tester.pumpAndSettle();

      final banner = find.byType(HouseStatusBanner);
      expect(find.text(message), findsOneWidget);
      expect(
        tester
            .getSemantics(banner)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      final firstEmptyField = email.trim().isEmpty ? emailField : passwordField;
      expect(
        tester.widget<TextField>(firstEmptyField).focusNode!.hasFocus,
        isTrue,
      );

      await tester.enterText(firstEmptyField, 'example');
      await tester.pumpAndSettle();
      expect(banner, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
