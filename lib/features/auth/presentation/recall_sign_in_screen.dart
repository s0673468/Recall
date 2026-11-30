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

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (widget.controller.state.authSubmitting ||
        email.isEmpty ||
        password.isEmpty) {
      return;
    }
    await widget.controller.signIn(email: email, password: password);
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
                          SizedBox(
                            height:
                                MediaQuery.textScalerOf(
                                  context,
                                ).scale(HsType.caption.fontSize!) *
                                HsType.caption.height! *
                                4,
                            child: SingleChildScrollView(
                              child: state.error == null
                                  ? const SizedBox.shrink()
                                  : Padding(
                                      padding: const EdgeInsets.only(
                                        top: HsSpace.relatedLines,
                                      ),
                                      child: HouseStatusBanner(
                                        message: state.error!,
                                        status: HouseStatus.danger,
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
