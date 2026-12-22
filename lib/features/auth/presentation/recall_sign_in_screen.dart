import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/widgets/book/book_layout.dart';
import '../../../core/widgets/book/book_page.dart';
import '../../../core/widgets/book/foot_key.dart';
import '../../../theme/recall_palette.dart';
import '../../../theme/recall_theme.dart';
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
    final ink = palette.onEndpaper, soft = palette.onEndpaperSoft;
    final spread = BookLayout.isSpread(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: recallSystemBars(palette.endpaper),
      child: Scaffold(
        backgroundColor: palette.endpaper,
        body: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final state = widget.controller.state;
            final error =
                _validationMessage ??
                (_dismissedAuthError ? null : state.error);
            return Column(
              children: [
                Expanded(
                  child: SafeArea(
                    left: false,
                    right: false,
                    bottom: false,
                    child: BookSpread(
                      fold: false,
                      top: BookLayout.sink(context) + BookLayout.headHeight,
                      left: BookStatement(
                        recallAppName,
                        color: ink,
                        cover: true,
                      ),
                      right: [
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.only(top: spread ? 8 : 48),
                            child: AutofillGroup(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  BookField(
                                    fieldKey: const Key('recall_sign_in_email'),
                                    controller: _email,
                                    focusNode: _emailFocus,
                                    hint: 'Email',
                                    ink: ink,
                                    soft: soft,
                                    onChanged: _clearValidation,
                                    keyboardType: TextInputType.emailAddress,
                                    autofillHints: const [AutofillHints.email],
                                    action: TextInputAction.next,
                                  ),
                                  const SizedBox(height: 16),
                                  BookField(
                                    fieldKey: const Key(
                                      'recall_sign_in_password',
                                    ),
                                    controller: _password,
                                    focusNode: _passwordFocus,
                                    hint: 'Password',
                                    obscure: true,
                                    ink: ink,
                                    soft: soft,
                                    onChanged: _clearValidation,
                                    autofillHints: const [
                                      AutofillHints.password,
                                    ],
                                    action: TextInputAction.done,
                                    onSubmitted: (_) => _submit(),
                                  ),
                                  if (error != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 20),
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          error,
                                          style: RecallType.ui(ink, size: 17),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                FootKey(
                  key: const Key('recall_sign_in_submit'),
                  label: state.authSubmitting ? 'Signing in…' : 'Sign in',
                  color: palette.brightness == Brightness.dark
                      ? palette.accent
                      : palette.onEndpaper,
                  onColor: palette.brightness == Brightness.dark
                      ? palette.onAccent
                      : palette.endpaper,
                  onPressed: state.authSubmitting ? null : _submit,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
