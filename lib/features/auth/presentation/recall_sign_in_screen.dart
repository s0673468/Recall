import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../theme/ui_tokens.dart';
import '../../review/application/review_controller.dart';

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

  void _clearValidation() {
    if (_validationMessage != null) {
      setState(() => _validationMessage = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(recallPageMargin(context)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: ListenableBuilder(
              listenable: widget.controller,
              builder: (context, _) {
                final state = widget.controller.state;
                final error =
                    _validationMessage ??
                    (_dismissedAuthError ? null : state.error);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const HousePageHeader(
                      title: recallAppName,
                      contextLine: 'Spaced repetition',
                    ),
                    const SizedBox(height: HsSpace.titleToContent),
                    HousePanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const ExcludeSemantics(
                            child: Text('Email', style: HsField.labelStyle),
                          ),
                          const SizedBox(height: HsSpace.relatedLines),
                          Semantics(
                            label: 'Email',
                            textField: true,
                            child: TextField(
                              key: const Key('recall_sign_in_email'),
                              controller: _email,
                              focusNode: _emailFocus,
                              onChanged: (_) => _clearValidation(),
                              keyboardType: TextInputType.emailAddress,
                              autocorrect: false,
                              enableSuggestions: false,
                              autofillHints: const [AutofillHints.email],
                              textInputAction: TextInputAction.next,
                            ),
                          ),
                          const SizedBox(height: HsSpace.titleToContent),
                          const ExcludeSemantics(
                            child: Text('Password', style: HsField.labelStyle),
                          ),
                          const SizedBox(height: HsSpace.relatedLines),
                          Semantics(
                            label: 'Password',
                            textField: true,
                            child: TextField(
                              key: const Key('recall_sign_in_password'),
                              controller: _password,
                              focusNode: _passwordFocus,
                              onChanged: (_) => _clearValidation(),
                              obscureText: true,
                              autofillHints: const [AutofillHints.password],
                              onSubmitted: (_) => _submit(),
                            ),
                          ),
                          const SizedBox(height: HsSpace.titleToContent),
                          FilledButton(
                            onPressed: state.authSubmitting ? null : _submit,
                            child: Text(
                              state.authSubmitting ? 'Signing in…' : 'Sign in',
                            ),
                          ),
                          // Errors take room only while shown, so the card
                          // ends at the button. Long errors scroll inside a
                          // four-caption-line cap at any text scale.
                          AnimatedSize(
                            duration: HouseMotion.duration(
                              context,
                              HouseMotion.fast,
                            ),
                            curve: HouseMotion.standard,
                            alignment: Alignment.topCenter,
                            child: error == null
                                ? const SizedBox.shrink()
                                : ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight:
                                          MediaQuery.textScalerOf(
                                            context,
                                          ).scale(HsType.caption.fontSize!) *
                                          HsType.caption.height! *
                                          4,
                                    ),
                                    child: SingleChildScrollView(
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          top: HsSpace.relatedLines,
                                        ),
                                        child: HouseStatusBanner(
                                          message: error,
                                          status: HouseStatus.danger,
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
