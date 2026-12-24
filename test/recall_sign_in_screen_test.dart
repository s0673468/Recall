import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health_anki_flutter/features/auth/presentation/recall_sign_in_screen.dart';
import 'package:health_anki_flutter/features/review/application/review_controller.dart';
import 'package:health_anki_flutter/features/review/application/review_state.dart';
import 'package:house_style/house_style.dart';
import 'package:health_anki_flutter/theme/recall_palette.dart';
import 'package:health_anki_flutter/theme/recall_theme.dart';

import 'support/study_page.dart';

class _RecordingController extends ChangeNotifier implements ReviewController {
  final submissions = <({String email, String password})>[];
  ReviewState _state = const ReviewState(loading: false);
  late Completer<String> _signInResult;

  @override
  ReviewState get state => _state;

  @override
  Future<void> signIn({required String email, required String password}) async {
    submissions.add((email: email, password: password));
    _signInResult = Completer<String>();
    _state = _state.copyWith(authSubmitting: true, error: null);
    notifyListeners();

    final error = await _signInResult.future;
    _state = _state.copyWith(authSubmitting: false, error: error);
    notifyListeners();
  }

  void failSignIn(String error) => _signInResult.complete(error);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _emailField = find.byKey(const Key('recall_sign_in_email'));
final _passwordField = find.byKey(const Key('recall_sign_in_password'));
final _signInButton = studyKey('Sign in');

Future<_RecordingController> _pumpSignIn(WidgetTester tester) async {
  final controller = _RecordingController();
  addTearDown(controller.dispose);
  tester.view.physicalSize = const Size(320, 780);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildRecallTheme(RecallPalette.night),
      debugShowCheckedModeBanner: false,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: RecallSignInScreen(controller: controller),
    ),
  );
  return controller;
}

Future<void> _submitFromKeyboard(WidgetTester tester) async {
  await tester.showKeyboard(_passwordField);
  await tester.testTextInput.receiveAction(TextInputAction.done);
}

void main() {
  setUpAll(loadStudyFonts);

  for (final (email, password, message) in [
    ('', '', 'Enter your email and password.'),
    ('   ', 'local-only', 'Enter your email.'),
    ('learner@example.invalid', '', 'Enter your password.'),
  ]) {
    testWidgets('empty sign-in announces "$message" and focuses the field', (
      tester,
    ) async {
      final controller = await _pumpSignIn(tester);

      if (email.isNotEmpty) await tester.enterText(_emailField, email);
      if (password.isNotEmpty) {
        await tester.enterText(_passwordField, password);
        await _submitFromKeyboard(tester);
      } else {
        await tester.tap(_signInButton);
      }
      await tester.pumpAndSettle();

      final banner = find.text(message);
      expect(banner, findsOneWidget);
      expect(controller.submissions, isEmpty);
      expect(
        tester
            .getSemantics(banner)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      final firstEmptyField = email.trim().isEmpty
          ? _emailField
          : _passwordField;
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

  for (final useKeyboard in [false, true]) {
    final submitPath = useKeyboard ? 'keyboard' : 'button';
    testWidgets(
      '$submitPath sign-in dismisses a stale error after validation',
      (tester) async {
        final controller = await _pumpSignIn(tester);
        const email = 'Learner@example.invalid';
        const password = '  local only  ';
        final authError = find.text('Wrong email or password.');

        Future<void> submit() async {
          if (useKeyboard) {
            await _submitFromKeyboard(tester);
          } else {
            await tester.tap(_signInButton);
          }
          // Not until all is still: the dot breathes while he waits.
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        }

        for (final control in [_emailField, _passwordField, _signInButton]) {
          final size = tester.getSize(control);
          expect(size.width, greaterThanOrEqualTo(48));
          expect(size.height, greaterThanOrEqualTo(48));
        }
        await tester.enterText(_emailField, '  $email  ');
        await tester.enterText(_passwordField, password);
        await submit();
        expect(controller.submissions, [(email: email, password: password)]);

        final loadingButton = studyKey('Signing in…');
        expect(tester.widget<HouseMainButton>(loadingButton).onPressed, isNull);
        await tester.tap(loadingButton);
        await _submitFromKeyboard(tester);
        await tester.pump(const Duration(seconds: 1));
        expect(controller.submissions, hasLength(1));
        expect(find.semantics.byLabel('Recall, working'), findsOne);

        controller.failSignIn('Wrong email or password.');
        await tester.pumpAndSettle();
        expect(authError, findsOneWidget);

        await tester.enterText(_passwordField, '');
        await submit();
        expect(find.text('Enter your password.'), findsOneWidget);
        expect(authError, findsNothing);
        expect(controller.submissions, hasLength(1));

        const replacementPassword = 'another local password';
        await tester.enterText(_passwordField, replacementPassword);
        await tester.pumpAndSettle();
        expect(authError, findsNothing, reason: 'The previous error is stale.');
        expect(find.text('Enter your password.'), findsNothing);
        expect(controller.submissions, hasLength(1));

        await submit();
        expect(controller.submissions, [
          (email: email, password: password),
          (email: email, password: replacementPassword),
        ]);
        controller.failSignIn('Wrong email or password.');
        await tester.pumpAndSettle();
        expect(authError, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('a long error can be read in full and never moves the key', (
    tester,
  ) async {
    final controller = await _pumpSignIn(tester);
    final key = tester.getRect(_signInButton);
    // Where the main button is on every screen.
    expect(key.bottom, 780 - 100);

    await tester.enterText(_emailField, 'learner@example.invalid');
    await tester.enterText(_passwordField, 'local only');
    await tester.tap(_signInButton);
    await tester.pump(const Duration(seconds: 1));
    final message = 'Synthetic sign-in failure. ' * 12;
    controller.failSignIn(message);
    await tester.pumpAndSettle();
    expect(tester.getRect(_signInButton), key);

    final error = find.text(message);
    final page = find
        .ancestor(of: error, matching: find.byType(Scrollable))
        .last;
    final position = tester.state<ScrollableState>(page).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(tester.getRect(error).bottom, lessThanOrEqualTo(key.top));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
