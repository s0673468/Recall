import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

import '../../../../theme/ui_tokens.dart';
import '../../../review/application/fsrs_engine.dart';
import '../../../review/data/models.dart';
import '../../../review/domain/study_day.dart';
import '../../../review/application/review_controller.dart';
import '../../../reminders/application/study_reminder_controller.dart';
import '../../application/recall_prefs_controller.dart';
import '../../domain/recall_prefs.dart';

/// Recall's settings surface: scheduling
/// (retention, new-cards/day, new-card order), per-deck new-card overrides, and
/// the account sign-out (relocated from the Stats tab).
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

/// The compact scheduler readout used in Settings. It reports the effective
/// configuration, not merely the last row seen: suggested parameters remain
/// visible while the engine continues to use package defaults.
class FsrsOptimizerStatusLine extends StatelessWidget {
  final FsrsEngine engine;
  final Listenable? changes;

  const FsrsOptimizerStatusLine({
    super.key,
    required this.engine,
    this.changes,
  });

  String get label => switch (engine.configurationStatus) {
    FsrsConfigurationStatus.packageDefaults =>
      'Using the standard review schedule.',
    FsrsConfigurationStatus.suggested =>
      'A personalized schedule has been calculated. '
          'Recall is still using the standard schedule.',
    FsrsConfigurationStatus.applied =>
      'Using a schedule based on your reviews.${_fittedLabel()}',
  };

  String _fittedLabel() {
    final fittedAt = engine.fittedAt;
    if (fittedAt == null) return '';
    final date = fittedAt.toIso8601String().substring(0, 10);
    return ' Last updated $date.';
  }

  Widget _line(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    leading: const Icon(Icons.tune, color: HsColors.textMuted),
    title: Text(
      label,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: HsColors.textSecondary),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final changes = this.changes;
    if (changes == null) return _line(context);
    return ListenableBuilder(
      listenable: changes,
      builder: (context, _) => _line(context),
    );
  }
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// Live value while the retention slider is being dragged (committed on
  /// change-end so we don't spam the cloud on every tick).
  double? _dragRetention;
  Future<List<double>>? _stabilities;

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
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: HsColors.canvas,
      body: Material(
        color: HsColors.canvas,
        child: SafeArea(
          child: ListenableBuilder(
            listenable: Listenable.merge([widget.prefs, widget.controller]),
            builder: (context, _) => Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    recallPageMargin(context),
                    HsSpace.relatedLines,
                    recallPageMargin(context),
                    HsSpace.betweenSections,
                  ),
                  children: [
                    const HousePushedHeader(title: 'Settings'),
                    const SizedBox(height: HsSpace.titleToContent),
                    if (_canEdit) ...[
                      _schedulingCard(context),
                      if (widget.reminder != null) ...[
                        const SizedBox(height: (6 * HsSpace.grid)),
                        _reminderCard(context, widget.reminder!),
                      ],
                      const SizedBox(height: (6 * HsSpace.grid)),
                      _perDeckCard(context),
                    ] else if (_currentSession)
                      const Text('Loading study settings…')
                    else
                      const Text('Settings are unavailable for this session.'),
                    if (_currentSession) ...[
                      const SizedBox(height: (6 * HsSpace.grid)),
                      _accountCard(context),
                    ],
                    const SizedBox(height: HsSpace.betweenSections),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _section({
    required String title,
    String? subtitle,
    required Widget child,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleMedium),
      if (subtitle != null) ...[
        const SizedBox(height: HsSpace.relatedLines),
        Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
      ],
      const SizedBox(height: HsSpace.titleToContent),
      child,
    ],
  );

  // ── Scheduling ──

  Widget _schedulingCard(BuildContext context) {
    final retention = _dragRetention ?? _prefs.desiredRetention;
    return _section(
      title: 'Scheduling',
      subtitle: 'Choose how often you want to remember a card during review.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Memory target',
                  style: TextStyle(
                    color: HsColors.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: (3 * HsSpace.grid)),
              Text('${(retention * 100).round()}%', style: HsType.numeral),
            ],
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
            label: 'Memory target: ${(retention * 100).round()}%',
            semanticFormatterCallback: (value) => '${(value * 100).round()}%',
            activeColor: HsColors.accent,
            onChanged: (v) => setState(() => _dragRetention = v),
            onChangeEnd: (v) {
              _apply(_prefs.copyWith(desiredRetention: v));
              setState(() => _dragRetention = null);
            },
          ),
          if (_currentSession)
            FutureBuilder<List<double>>(
              key: ValueKey((widget.ownerId, widget.controller)),
              future: _stabilities ??= _loadStabilities(),
              builder: (context, snapshot) {
                final cards = snapshot.data;
                if (cards == null || cards.isEmpty) {
                  return const SizedBox.shrink();
                }
                String estimate(double target) {
                  final daily = widget.controller.engine.reviewsPerDay(
                    cards,
                    target,
                  );
                  final count = daily < .5 ? '<1' : daily.round().toString();
                  return '${(target * 100).round()}%: about $count';
                }

                return Text(
                  (retention * 100).round() == 90
                      ? '${estimate(.9)} a day'
                      : '${estimate(retention)} a day · ${estimate(.9)}',
                  style: Theme.of(context).textTheme.bodySmall,
                );
              },
            ),
          const Divider(color: HsColors.rule, height: HsSpace.betweenSections),
          _stepperRow(
            label: 'New cards / day',
            value: _prefs.newLimitDefault,
            onChanged: (v) => _apply(_prefs.copyWith(newLimitDefault: v)),
          ),
          Text(
            StudyDay.resetDescription,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: HsSpace.titleToContent),
          const Text(
            'Order of new cards',
            style: TextStyle(
              color: HsColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: HsSpace.relatedLines),
          HouseSegmented<NewOrder>(
            options: {for (final order in NewOrder.values) order: order.label},
            selected: _prefs.newOrder,
            onChanged: (order) {
              if (order != _prefs.newOrder) {
                _apply(_prefs.copyWith(newOrder: order));
              }
            },
          ),
          const SizedBox(height: (6 * HsSpace.grid)),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Scheduler details'),
            children: [
              FsrsOptimizerStatusLine(
                engine: widget.controller.engine,
                changes: widget.controller,
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Per-deck limits ──

  Widget _reminderCard(BuildContext context, StudyReminderController reminder) {
    return ListenableBuilder(
      listenable: reminder,
      builder: (context, _) {
        final settings = reminder.value;
        return _section(
          title: 'Study reminder',
          subtitle: 'A daily notification on this device.',
          child: Column(
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Daily reminder'),
                value: settings.enabled,
                onChanged: (enabled) async {
                  try {
                    final applied = await reminder.setEnabled(enabled);
                    if (!applied && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: const Text(
                            'Notifications are off. Enable them in system settings to use reminders.',
                          ),
                          action: SnackBarAction(
                            label: 'Settings',
                            onPressed: () =>
                                unawaited(reminder.openNotificationSettings()),
                          ),
                        ),
                      );
                    }
                  } catch (_) {
                    if (context.mounted) {
                      _showError(
                        context,
                        'Could not update the reminder. Try again.',
                      );
                    }
                  }
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: settings.enabled,
                title: const Text('Reminder time'),
                trailing: TextButton(
                  onPressed: settings.enabled
                      ? () => _chooseReminderTime(context, reminder)
                      : null,
                  child: Text(
                    HouseFormat.time(
                      DateTime(2026, 1, 1, settings.hour, settings.minute),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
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
        _showError(context, 'Could not update the reminder time. Try again.');
      }
    }
  }

  void _showError(BuildContext context, String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  // ── Per-deck limits ──

  Widget _perDeckCard(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final decks = widget.controller.state.decks;
        final customLimits = _prefs.perDeck.length;
        return ExpansionTile(
          tilePadding: EdgeInsets.zero,
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          title: const Text('Per-deck new-card limits'),
          subtitle: Text(
            decks.isEmpty
                ? 'Your decks will appear here after they sync.'
                : '${_prefs.newLimitDefault} new cards a day by default'
                      '${customLimits == 0 ? '' : ' · $customLimits with their own limit'}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          children: [
            for (var i = 0; i < decks.length; i++) ...[
              if (i > 0) const Divider(height: (6 * HsSpace.grid)),
              _deckOverrideRow(
                name: decks[i].name.replaceAll('::', '  ›  '),
                override: _prefs.perDeck[decks[i].deckId],
                onSet: (v) =>
                    _apply(_prefs.withDeckOverride(decks[i].deckId, v)),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _deckOverrideRow({
    required String name,
    required int? override,
    required ValueChanged<int?> onSet,
  }) {
    final active = override != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: HsSpace.relatedLines),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: Theme.of(context).textTheme.bodyMedium),
          if (active)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: HsSpace.relatedLines,
              children: [
                _stepper(
                  label: name,
                  value: override,
                  onChanged: (v) => onSet(v),
                ),
                TextButton(
                  onPressed: () => onSet(null),
                  child: Text(
                    'Use default',
                    semanticsLabel: 'Use default new-card limit for $name',
                  ),
                ),
              ],
            )
          else
            TextButton(
              onPressed: () => onSet(_prefs.newLimitDefault),
              child: Text(
                'Set a limit',
                semanticsLabel: 'Set new-card limit for $name',
              ),
            ),
        ],
      ),
    );
  }

  // ── Account ──

  Widget _accountCard(BuildContext context) {
    return _section(
      title: 'Account',
      subtitle: widget.controller.currentUser?.email,
      child: Align(
        alignment: Alignment.centerLeft,
        child: HouseSignOutButton(
          onSignOut: () async {
            try {
              await widget.controller.signOut();
              if (context.mounted) Navigator.of(context).maybePop();
            } on PendingSyncException catch (error) {
              if (context.mounted) _showError(context, error.userMessage);
            } catch (_) {
              if (context.mounted) {
                _showError(context, 'Could not sign out. Try again.');
              }
            }
          },
        ),
      ),
    );
  }

  // ── Shared stepper widgets ──

  Widget _stepperRow({
    required String label,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    final title = Text(
      label,
      style: const TextStyle(
        color: HsColors.textPrimary,
        fontWeight: FontWeight.w500,
      ),
    );
    final control = _stepper(label: label, value: value, onChanged: onChanged);
    return LayoutBuilder(
      builder: (context, constraints) {
        final largeType = MediaQuery.textScalerOf(context).scale(14) > 18;
        if (constraints.maxWidth < 360 || largeType) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              const SizedBox(height: HsSpace.relatedLines),
              control,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: title),
            control,
          ],
        );
      },
    );
  }

  Widget _stepper({
    required String label,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          constraints: const BoxConstraints(
            minWidth: HsLayout.touchTarget,
            minHeight: HsLayout.touchTarget,
          ),
          tooltip: 'Decrease $label',
          icon: const Icon(Icons.remove_circle_outline),
          color: HsColors.textMuted,
          onPressed: value <= 0
              ? null
              : () => onChanged((value - 1).clamp(0, RecallPrefs.maxNewLimit)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: HsSpace.relatedLines),
          child: Text(
            '$value',
            textAlign: TextAlign.center,
            style: HsType.numeral,
          ),
        ),
        IconButton(
          constraints: const BoxConstraints(
            minWidth: HsLayout.touchTarget,
            minHeight: HsLayout.touchTarget,
          ),
          tooltip: 'Increase $label',
          icon: const Icon(Icons.add_circle_outline),
          color: HsColors.textSecondary,
          onPressed: value >= RecallPrefs.maxNewLimit
              ? null
              : () => onChanged((value + 1).clamp(0, RecallPrefs.maxNewLimit)),
        ),
      ],
    );
  }
}
