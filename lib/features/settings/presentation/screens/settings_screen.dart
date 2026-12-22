import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_link.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../core/widgets/book/book_sheet.dart';
import '../../../../theme/recall_look.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../../reminders/application/study_reminder_controller.dart';
import '../../../review/application/fsrs_engine.dart';
import '../../../review/application/review_controller.dart';
import '../../../review/data/models.dart';
import '../../../review/domain/study_day.dart';
import '../../application/recall_prefs_controller.dart';
import '../../domain/recall_prefs.dart';

/// How Recall looks and how much it asks of him. Study settings follow his
/// account; the look stays on this device.
class SettingsScreen extends StatefulWidget {
  final RecallPrefsController prefs;
  final ReviewController controller;
  final String ownerId;
  final StudyReminderController? reminder;
  final bool nativeIos;

  const SettingsScreen({
    super.key,
    required this.prefs,
    required this.controller,
    required this.ownerId,
    this.reminder,
    this.nativeIos = false,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// What the scheduler really runs on, not merely the last row seen: a
/// suggested schedule is named while the standard one stays in use.
String describeSchedule(FsrsEngine engine) =>
    switch (engine.configurationStatus) {
      FsrsConfigurationStatus.packageDefaults =>
        'You’re on the standard schedule.',
      FsrsConfigurationStatus.suggested =>
        'A schedule fitted to you is ready, but you’re still on the standard '
            'one.',
      FsrsConfigurationStatus.applied =>
        'Your schedule is fitted to how you remember.',
    };

class _SettingsScreenState extends State<SettingsScreen> {
  /// Live value while the slider moves; saved once it is let go.
  double? _dragRetention;
  Future<List<double>>? _stabilities;
  bool _signingOut = false;

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ownerId != oldWidget.ownerId ||
        widget.controller != oldWidget.controller) {
      _stabilities = null;
      _dragRetention = null;
    }
  }

  Future<List<double>> _loadStabilities() async {
    final controller = widget.controller;
    final owner = widget.ownerId;
    final decks = await controller.api.fetchDecks();
    if (controller.currentUser?.id != owner) return const [];
    return controller.api.fetchReviewStabilities(
      ownerId: owner,
      includedDeckIds: automaticReviewDeckIds(decks),
      excludeCardIds: controller.hiddenCardIds,
    );
  }

  RecallPrefs get _prefs => widget.prefs.value;

  bool get _canEdit => widget.prefs.canEditFor(widget.ownerId);

  bool get _currentSession =>
      widget.ownerId == widget.controller.currentUser?.id;

  void _apply(RecallPrefs next) {
    if (_canEdit) unawaited(widget.prefs.update(next));
  }

  @override
  Widget build(BuildContext context) => BookLeaf(
    child: ListenableBuilder(
      listenable: Listenable.merge([widget.prefs, widget.controller]),
      builder: (context, _) {
        final palette = context.palette;
        final spread = BookLayout.isSpread(context);
        return BookSpread(
          left: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BookStatement('Settings'),
              const BookLabel('Look', top: 28),
              ValueListenableBuilder(
                valueListenable: RecallLook.mode,
                builder: (context, mode, _) => BookChoice<ThemeMode>(
                  options: const {
                    ThemeMode.dark: 'Dark',
                    ThemeMode.light: 'Light',
                    ThemeMode.system: kIsWeb
                        ? 'Match my device'
                        : 'Match my phone',
                  },
                  selected: mode,
                  onChanged: (next) => unawaited(RecallLook.choose(next)),
                ),
              ),
            ],
          ),
          right: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_canEdit) ...[
                    ..._studying(spread),
                    if (widget.reminder case final reminder?)
                      _reminder(reminder),
                    BookFold(
                      title: 'New cards by deck',
                      builder: (_) => _byDeck(),
                    ),
                    if (_currentSession)
                      BookFold(
                        title: 'How your schedule works',
                        builder: (_) => _schedule(),
                      ),
                  ] else
                    Padding(
                      padding: EdgeInsets.only(top: spread ? 0 : 28),
                      child: Text(
                        _currentSession
                            ? 'Getting your study settings.'
                            : 'Sign in again to see your study settings.',
                        style: RecallType.note(palette),
                      ),
                    ),
                  if (_currentSession)
                    Padding(
                      padding: const EdgeInsets.only(top: 28),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: BookLink(
                          key: const Key('recall_sign_out'),
                          label: 'Sign out',
                          line: palette.rule,
                          onTap: _signingOut ? null : _signOut,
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
  );

  TextStyle get _line => RecallType.entry(context.palette.ink);

  List<Widget> _studying(bool spread) {
    final retention = _dragRetention ?? _prefs.desiredRetention;
    final percent = (retention * 100).round();
    return [
      Padding(
        padding: EdgeInsets.only(top: spread ? 0 : 28),
        child: ExcludeSemantics(
          child: Text('Remember $percent of every 100 cards', style: _line),
        ),
      ),
      Slider(
        value: retention.clamp(
          RecallPrefs.minRetention,
          RecallPrefs.maxRetention,
        ),
        min: RecallPrefs.minRetention,
        max: RecallPrefs.maxRetention,
        divisions:
            ((RecallPrefs.maxRetention - RecallPrefs.minRetention) / 0.01)
                .round(),
        semanticFormatterCallback: (value) =>
            'Remember ${(value * 100).round()} of every 100 cards',
        onChanged: (value) => setState(() => _dragRetention = value),
        onChangeEnd: (value) {
          _apply(_prefs.copyWith(desiredRetention: value));
          setState(() => _dragRetention = null);
        },
      ),
      const SizedBox(height: 12),
      _Stepper(
        title: 'New cards a day',
        value: _prefs.newLimitDefault,
        onChanged: (value) => _apply(_prefs.copyWith(newLimitDefault: value)),
      ),
      const SizedBox(height: 12),
      Text('Start with new cards that are', style: _line),
      BookChoice<NewOrder>(
        options: {for (final order in NewOrder.values) order: order.label},
        selected: _prefs.newOrder,
        onChanged: (order) {
          if (order != _prefs.newOrder) {
            _apply(_prefs.copyWith(newOrder: order));
          }
        },
      ),
      const SizedBox(height: 12),
    ];
  }

  Widget _schedule() {
    final style = RecallType.note(context.palette);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(describeSchedule(widget.controller.engine), style: style),
          FutureBuilder<List<double>>(
            key: ValueKey((widget.ownerId, widget.controller)),
            future: _stabilities ??= _loadStabilities(),
            builder: (context, snapshot) {
              final cards = snapshot.data;
              if (cards == null || cards.isEmpty) {
                return const SizedBox.shrink();
              }
              final target = _dragRetention ?? _prefs.desiredRetention;
              final daily = widget.controller.engine
                  .reviewsPerDay(cards, target)
                  .round();
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  'Remembering ${(target * 100).round()} of every 100 takes '
                  '${daily < 1 ? 'less than one card' : 'about $daily cards'} '
                  'a day.',
                  style: style,
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          Text(StudyDay.resetDescription, style: style),
        ],
      ),
    );
  }

  Widget _reminder(StudyReminderController reminder) => ListenableBuilder(
    listenable: reminder,
    builder: (context, _) {
      final settings = reminder.value;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: InkWell(
              onTap: () => unawaited(_setReminder(reminder, !settings.enabled)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Row(
                  children: [
                    Expanded(child: Text('Remind me to study', style: _line)),
                    Switch(
                      value: settings.enabled,
                      onChanged: (enabled) =>
                          unawaited(_setReminder(reminder, enabled)),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (settings.enabled)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: BookLink(
                key: const Key('recall_reminder_time'),
                label: 'Every day at ${settings.formattedTime}',
                onTap: () => _chooseReminderTime(context, reminder),
              ),
            ),
        ],
      );
    },
  );

  Future<void> _setReminder(
    StudyReminderController reminder,
    bool enabled,
  ) async {
    try {
      final applied = await reminder.setEnabled(enabled);
      if (!applied && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Notifications are off for Recall.'),
            action: SnackBarAction(
              label: 'Turn on',
              onPressed: () => unawaited(reminder.openNotificationSettings()),
            ),
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        _showError(context, 'Couldn’t change the reminder. Try again.');
      }
    }
  }

  Future<void> _chooseReminderTime(
    BuildContext context,
    StudyReminderController reminder,
  ) async {
    final current = reminder.value;
    TimeOfDay? selected;
    if (widget.nativeIos) {
      var draft = DateTime(2026, 1, 1, current.hour, current.minute);
      selected = await showCupertinoModalPopup<TimeOfDay>(
        context: context,
        builder: (sheetContext) => Container(
          height: 300,
          color: CupertinoColors.systemBackground.resolveFrom(sheetContext),
          child: SafeArea(
            top: false,
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: CupertinoButton(
                    onPressed: () => Navigator.of(
                      sheetContext,
                    ).pop(TimeOfDay(hour: draft.hour, minute: draft.minute)),
                    child: const Text('Done'),
                  ),
                ),
                Expanded(
                  child: CupertinoDatePicker(
                    mode: CupertinoDatePickerMode.time,
                    use24hFormat: true,
                    initialDateTime: draft,
                    onDateTimeChanged: (value) => draft = value,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      selected = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
      );
    }
    if (selected == null) return;
    try {
      await reminder.setTime(hour: selected.hour, minute: selected.minute);
    } catch (_) {
      if (context.mounted) {
        _showError(context, 'Couldn’t change the time. Try again.');
      }
    }
  }

  void _showError(BuildContext context, String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _byDeck() {
    final decks = widget.controller.state.decks;
    return Padding(
      padding: const EdgeInsets.only(left: 24, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (decks.isEmpty)
            Text('No decks yet.', style: RecallType.note(context.palette)),
          for (final deck in decks)
            _DeckLimit(
              name: deck.name
                  .replaceFirst(RegExp('^opt-in::', caseSensitive: false), '')
                  .replaceAll('::', ': '),
              limit: _prefs.perDeck[deck.deckId],
              onChanged: (limit) =>
                  _apply(_prefs.withDeckOverride(deck.deckId, limit)),
              start: _prefs.newLimitDefault,
            ),
        ],
      ),
    );
  }

  Future<void> _signOut() async {
    final choice = await showBookSheet(
      context,
      title: 'Sign out? You can sign back in any time.',
      groups: const [
        [
          (value: 'out', label: 'Sign out'),
          (value: 'stay', label: 'Stay signed in'),
        ],
      ],
    );
    if (choice != 'out' || !mounted) return;
    setState(() => _signingOut = true);
    try {
      await widget.controller.signOut();
      if (mounted) await Navigator.of(context).maybePop();
    } on PendingSyncException catch (error) {
      if (mounted) _showError(context, error.userMessage);
    } catch (_) {
      if (mounted) _showError(context, 'Couldn’t sign out. Try again.');
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }
}

/// A whole number to nudge up or down.
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.title,
    required this.value,
    required this.onChanged,
    this.about,
  });

  final String title;
  final int value;
  final ValueChanged<int> onChanged;

  /// What the number is for, when the title alone doesn't say it aloud.
  final String? about;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final name = about ?? title;
    void to(int next) => onChanged(next.clamp(0, RecallPrefs.maxNewLimit));
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      children: [
        Text(title, style: RecallType.entry(palette.ink)),
        // The plus sign itself ends on the page's edge.
        Transform.translate(
          offset: const Offset(13, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Fewer: $name',
                icon: const Icon(Icons.remove, size: 22),
                color: palette.ink,
                onPressed: value <= 0 ? null : () => to(value - 1),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 36),
                child: Text(
                  '$value',
                  textAlign: TextAlign.center,
                  semanticsLabel: '$name: $value',
                  style: RecallType.entry(palette.ink),
                ),
              ),
              IconButton(
                tooltip: 'More: $name',
                icon: const Icon(Icons.add, size: 22),
                color: palette.ink,
                onPressed: value >= RecallPrefs.maxNewLimit
                    ? null
                    : () => to(value + 1),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One deck that follows the daily number, or has its own.
class _DeckLimit extends StatelessWidget {
  const _DeckLimit({
    required this.name,
    required this.limit,
    required this.start,
    required this.onChanged,
  });

  final String name;
  final int? limit;
  final int start;
  final ValueChanged<int?> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final limit = this.limit;
    if (limit == null) {
      return BookEntry(
        title: name,
        quiet: true,
        semanticsLabel: 'Give $name its own number of new cards',
        onTap: () => onChanged(start),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Stepper(
            title: name,
            about: 'new cards a day from $name',
            value: limit,
            onChanged: onChanged,
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: BookLink(
              label: 'Same as the rest',
              line: palette.rule,
              onTap: () => onChanged(null),
            ),
          ),
        ],
      ),
    );
  }
}
