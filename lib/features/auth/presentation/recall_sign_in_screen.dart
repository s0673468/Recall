import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../core/widgets/book/book_layout.dart';
import '../../../core/widgets/book/book_page.dart';
import '../../../core/widgets/frame/app_head.dart';
import '../../../core/widgets/frame/main_button.dart';
import '../../../theme/recall_palette.dart';
import '../../../theme/recall_type.dart';
import '../../../theme/ui_tokens.dart';
import '../../review/application/review_controller.dart';

/// The cover of the book: its name, and the key to open it.
class RecallSignInScreen extends StatefulWidget {
  const RecallSignInScreen({super.key, required this.controller});

  final ReviewController controller;

  @override
  State<RecallSignInScreen> createState() => _RecallSignInScreenState();
}

class _RecallSignInScreenState extends State<RecallSignInScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  String? _validationMessage;
  bool _dismissedAuthError = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (widget.controller.state.authSubmitting) return;
    final email = _email.text.trim();
    final password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() {
        _dismissedAuthError = true;
        _validationMessage = email.isEmpty && password.isEmpty
            ? 'Enter your email and password.'
            : email.isEmpty
            ? 'Enter your email.'
            : 'Enter your password.';
      });
      (email.isEmpty ? _emailFocus : _passwordFocus).requestFocus();
      return;
    }
    setState(() {
      _dismissedAuthError = false;
      _validationMessage = null;
    });
    await widget.controller.signIn(email: email, password: password);
  }

  void _clearValidation(String _) {
    if (_validationMessage != null) {
      setState(() => _validationMessage = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final spread = BookLayout.isSpread(context);
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: houseSystemBars,
      child: Scaffold(
        backgroundColor: palette.page,
        body: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final state = widget.controller.state;
            final error =
                _validationMessage ??
                (_dismissedAuthError ? null : state.error);
            return SafeArea(
              left: false,
              right: false,
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppHead(
                    name: HouseName(
                      recallAppName,
                      dot: state.authSubmitting
                          ? HouseDot.working
                          : HouseDot.still,
                    ),
                  ),
                  Expanded(
                    child: BookSpread(
                      fold: false,
                      left: const BookStatement('Welcome back.'),
                      right: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.only(top: spread ? 0 : 32),
                            child: _fields(error),
                          ),
                        ),
                      ],
                    ),
                  ),
                  FractionallySizedBox(
                    alignment: Alignment.centerRight,
                    widthFactor: spread ? .5 : 1,
                    child: MainButton(
                      buttonKey: const Key('recall_sign_in_submit'),
                      label: state.authSubmitting ? 'Signing in…' : 'Sign in',
                      // Right above the keyboard while he types.
                      bar: typing,
                      facing: spread,
                      onPressed: state.authSubmitting ? null : _submit,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _fields(String? error) => AutofillGroup(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BookField(
          fieldKey: const Key('recall_sign_in_email'),
          controller: _email,
          focusNode: _emailFocus,
          hint: 'Email',
          onChanged: _clearValidation,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          action: TextInputAction.next,
        ),
        const SizedBox(height: 10),
        BookField(
          fieldKey: const Key('recall_sign_in_password'),
          controller: _password,
          focusNode: _passwordFocus,
          hint: 'Password',
          obscure: true,
          onChanged: _clearValidation,
          autofillHints: const [AutofillHints.password],
          action: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
        if (error != null) _Problem(error),
      ],
    ),
  );
}

/// What went wrong, under the fields. On a phone lying down that is behind the
/// button, so it comes into sight by itself.
class _Problem extends StatefulWidget {
  const _Problem(this.text);

  final String text;

  @override
  State<_Problem> createState() => _ProblemState();
}

class _ProblemState extends State<_Problem> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Semantics(
      liveRegion: true,
      child: Text(widget.text, style: RecallType.say(context.palette.care)),
    ),
  );
}
