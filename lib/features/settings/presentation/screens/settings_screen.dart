import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:house_style/house_style.dart';

import '../../../../core/platform/recall_platform.dart';
import '../../../../core/widgets/book/book_layout.dart';
import '../../../../core/widgets/book/book_link.dart';
import '../../../../core/widgets/book/book_page.dart';
import '../../../../core/widgets/book/book_sheet.dart';
import '../../../../theme/recall_palette.dart';
import '../../../../theme/recall_type.dart';
import '../../../reminders/application/study_reminder_controller.dart';
import '../../../review/application/fsrs_engine.dart';
import '../../../review/application/review_controller.dart';
import '../../../review/data/models.dart';
import '../../../review/domain/study_day.dart';
import '../../application/recall_prefs_controller.dart';
import '../../domain/recall_prefs.dart';
import '../widgets/time_sheet.dart';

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

/// One small click under the finger for every step.
void _click() {
  if (recallRunsAsNativeMobile()) unawaited(HapticFeedback.selectionClick());
}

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
    title: 'Settings',
    child: ListenableBuilder(
      listenable: Listenable.merge([widget.prefs, widget.controller]),
      builder: (context, _) {
        final spread = BookLayout.isSpread(context);
        return BookSpread(
          top: 8,
          left: _canEdit
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _studying(),
                )
              : Text(
                  _currentSession
                      ? 'Getting your study settings.'
                      : 'Sign in again to see your study settings.',
                  style: RecallType.say(context.palette.soft),
                ),
          right: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_canEdit) ...[
                    SizedBox(height: spread ? 0 : 16),
                    if (widget.reminder case final reminder?)
                      _reminder(reminder),
                    const Divider(),
                    HouseDisclosureRow(
                      title: 'New cards by deck',
                      detail: Builder(builder: (_) => _byDeck()),
                    ),
                    const Divider(),
                    if (_currentSession) ...[
                      HouseDisclosureRow(
                        title: 'How your schedule works',
                        detail: Builder(builder: (_) => _schedule()),
                      ),
                      const Divider(),
                    ],
                  ],
                  if (_currentSession)
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Builder(
                          builder: (button) => BookLink(
                            key: const Key('recall_sign_out'),
                            label: 'Sign out',
                            quiet: true,
                            onTap: _signingOut ? null : () => _signOut(button),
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
  );

  TextStyle get _line => RecallType.say(context.palette.ink);

  List<Widget> _studying() {
    final retention = _dragRetention ?? _prefs.desiredRetention;
    final percent = (retention * 100).round();
    return [
      // The slider below says all of this aloud.
      ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 16),
            Text('Remember', style: RecallType.say(context.palette.soft)),
            HouseBigNumber(value: '$percent', unit: 'of 100 cards', size: 80),
          ],
        ),
      ),
      const SizedBox(height: 4),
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
        onChanged: (value) {
          if ((value * 100).round() != percent) _click();
          setState(() => _dragRetention = value);
        },
        onChangeEnd: (value) {
          _apply(_prefs.copyWith(desiredRetention: value));
          setState(() => _dragRetention = null);
        },
      ),
      _cost(retention),
      const SizedBox(height: 28),
      _Stepper(
        title: 'New cards a day',
        value: _prefs.newLimitDefault,
        onChanged: (value) => _apply(_prefs.copyWith(newLimitDefault: value)),
      ),
      const SizedBox(height: 20),
      Text('Start with new cards that are', style: _line),
      const SizedBox(height: 8),
      HouseSegmented<NewOrder>(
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

  /// What remembering that much asks of him. The number moves with his thumb.
  Widget _cost(double target) => FutureBuilder<List<double>>(
    key: ValueKey((widget.ownerId, widget.controller)),
    future: _stabilities ??= _loadStabilities()..ignore(),
    builder: (context, snapshot) {
      final cards = snapshot.data ?? const [];
      final daily = cards.isEmpty
          ? 0
          : widget.controller.engine.reviewsPerDay(cards, target).round();
      final words = switch (daily) {
        < 1 => 'Less than one card a day',
        1 => 'About one card a day',
        _ => 'About $daily cards a day',
      };
      // Its line is kept free, so nothing below moves when it arrives.
      return AnimatedOpacity(
        opacity: cards.isEmpty ? 0 : 1,
        duration: HouseMotion.duration(context, HouseMotion.base),
        child: ExcludeSemantics(
          excluding: cards.isEmpty,
          child: Text(
            cards.isEmpty ? '' : words,
            style: RecallType.say(context.palette.soft),
          ),
        ),
      );
    },
  );

  Widget _schedule() {
    final style = RecallType.say(context.palette.soft);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(describeSchedule(widget.controller.engine), style: style),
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
          AnimatedSize(
            duration: HouseMotion.duration(context, HouseMotion.base),
            curve: HouseMotion.standard,
            alignment: Alignment.topLeft,
            child: !settings.enabled
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: BookLink(
                      key: const Key('recall_reminder_time'),
                      // Written like the phone's own clock: 19:00 or 7:00 PM.
                      label:
                          'Every day at ${TimeOfDay(hour: settings.hour, minute: settings.minute).format(context)}',
                      onTap: () => _chooseReminderTime(context, reminder),
                    ),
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
      selected = await showTimeSheet(
        context,
        title: 'Remind me every day at',
        initial: TimeOfDay(hour: current.hour, minute: current.minute),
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

  static final _optInPrefixRe = RegExp('^opt-in::', caseSensitive: false);

  Widget _byDeck() {
    final decks = widget.controller.state.decks;
    return Padding(
      padding: const EdgeInsets.only(left: 24, bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (decks.isEmpty)
            Text('No decks yet.', style: RecallType.say(context.palette.soft)),
          for (final deck in decks)
            _DeckLimit(
              name: deck.name
                  .replaceFirst(_optInPrefixRe, '')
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

  Future<void> _signOut(BuildContext button) async {
    final choice = await showBookSheet(
      context,
      under: button,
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

/// A whole number to nudge up or down. A key held down keeps going, faster
/// after a while, and only the number he stops at is saved.
class _Stepper extends StatefulWidget {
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
  State<_Stepper> createState() => _StepperState();
}

class _StepperState extends State<_Stepper> {
  /// Live value while a key is held.
  int? _held;
  Timer? _again;
  bool _up = true;

  int get _value => _held ?? widget.value;

  int _next(int by) => (_value + by).clamp(0, RecallPrefs.maxNewLimit);

  void _tap(int by) {
    final next = _next(by);
    if (next == _value) return;
    setState(() => _up = by > 0);
    _click();
    widget.onChanged(next);
  }

  void _hold(int by, [int steps = 0]) {
    // By ones first, then from ten to ten.
    final next = steps < 8
        ? _next(by)
        : (by > 0 ? (_value ~/ 10 + 1) * 10 : ((_value - 1) ~/ 10) * 10).clamp(
            0,
            RecallPrefs.maxNewLimit,
          );
    if (next != _value) _click();
    setState(() {
      _up = by > 0;
      _held = next;
    });
    if (next == 0 || next == RecallPrefs.maxNewLimit) return;
    _again = Timer(
      Duration(milliseconds: steps < 8 ? 110 : 220),
      () => _hold(by, steps + 1),
    );
  }

  void _letGo() {
    _again?.cancel();
    final held = _held;
    if (held == null) return;
    setState(() => _held = null);
    if (held != widget.value) widget.onChanged(held);
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final name = widget.about ?? widget.title;
    final value = _value;
    Widget key(IconData icon, String label, int by, {required bool works}) =>
        GestureDetector(
          onLongPressStart: works ? (_) => _hold(by) : null,
          // Stays on at the limit, or the number he let go of is never saved.
          onLongPressEnd: (_) => _letGo(),
          onLongPressCancel: _letGo,
          child: Tooltip(
            message: '$label: $name',
            // A long press belongs to the number here.
            triggerMode: TooltipTriggerMode.manual,
            child: IconButton(
              icon: Icon(icon, size: 22),
              color: palette.ink,
              onPressed: works ? () => _tap(by) : null,
            ),
          ),
        );
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 8,
      children: [
        Text(widget.title, style: RecallType.say(palette.ink)),
        DecoratedBox(
          decoration: BoxDecoration(
            color: palette.lift,
            borderRadius: const BorderRadius.all(
              Radius.circular(HsRadius.word),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              key(Icons.remove, 'Fewer', -1, works: value > 0),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44),
                // The old number makes way in the direction of the change.
                child: ClipRect(
                  child: AnimatedSwitcher(
                    duration: HouseMotion.duration(context, HouseMotion.base),
                    switchInCurve: HouseMotion.standard,
                    switchOutCurve: HouseMotion.leave,
                    transitionBuilder: (child, motion) {
                      final comes = child.key == ValueKey(value);
                      return FadeTransition(
                        opacity: motion,
                        child: SlideTransition(
                          position: motion.drive(
                            Tween(
                              begin: Offset(0, comes == _up ? .7 : -.7),
                              end: Offset.zero,
                            ),
                          ),
                          child: child,
                        ),
                      );
                    },
                    child: Text(
                      '$value',
                      key: ValueKey(value),
                      textAlign: TextAlign.center,
                      semanticsLabel: '$name: $value',
                      style: RecallType.say(palette.ink),
                    ),
                  ),
                ),
              ),
              key(Icons.add, 'More', 1, works: value < RecallPrefs.maxNewLimit),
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
              quiet: true,
              onTap: () => onChanged(null),
            ),
          ),
        ],
      ),
    );
  }
}
