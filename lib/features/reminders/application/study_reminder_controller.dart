import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/platform/recall_platform.dart';
import '../../review/domain/study_day.dart';

class StudyReminderSettings {
  final bool enabled;
  final int hour;
  final int minute;

  const StudyReminderSettings({
    required this.enabled,
    required this.hour,
    required this.minute,
  });

  StudyReminderSettings copyWith({bool? enabled, int? hour, int? minute}) =>
      StudyReminderSettings(
        enabled: enabled ?? this.enabled,
        hour: hour ?? this.hour,
        minute: minute ?? this.minute,
      );

  String get formattedTime =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

abstract class StudyReminderPlatform {
  Future<bool> requestPermission();
  Future<void> openNotificationSettings();
  Future<void> setOwner(String? ownerKey);
  Future<void> invalidateCount();
  Future<void> apply(
    StudyReminderSettings settings, {
    required int? dueCount,
    required bool studiedToday,
    DateTime? dueCountUpdatedAt,
    String? ownerKey,
  });
  Future<void> cancel();
}

class MethodChannelStudyReminderPlatform implements StudyReminderPlatform {
  static const _channel = MethodChannel('com.german.ankiReview/studyReminder');

  const MethodChannelStudyReminderPlatform();

  bool get _isNativeMobile => recallRunsAsNativeMobile();

  @override
  Future<bool> requestPermission() async {
    if (!_isNativeMobile) return true;
    return await _channel.invokeMethod<bool>('requestPermission') ?? false;
  }

  @override
  Future<void> openNotificationSettings() async {
    if (!_isNativeMobile) return;
    await _channel.invokeMethod<void>('openSettings');
  }

  @override
  Future<void> setOwner(String? ownerKey) async {
    if (!recallRunsAsNativeAndroid()) return;
    await _channel.invokeMethod<void>('setOwner', ownerKey);
  }

  @override
  Future<void> invalidateCount() async {
    if (!recallRunsAsNativeAndroid()) return;
    await _channel.invokeMethod<void>('invalidateCount');
  }

  @override
  Future<void> apply(
    StudyReminderSettings settings, {
    required int? dueCount,
    required bool studiedToday,
    DateTime? dueCountUpdatedAt,
    String? ownerKey,
  }) async {
    if (!_isNativeMobile) return;
    await _channel.invokeMethod<void>('apply', {
      'enabled': settings.enabled,
      'hour': settings.hour,
      'minute': settings.minute,
      'dueCount': dueCount,
      'studiedToday': studiedToday,
      if (recallRunsAsNativeAndroid()) ...{
        'ownerKey': ownerKey,
        if (dueCountUpdatedAt != null)
          'dueCountUpdatedAt': dueCountUpdatedAt.millisecondsSinceEpoch,
      },
    });
  }

  @override
  Future<void> cancel() async {
    if (!_isNativeMobile) return;
    await _channel.invokeMethod<void>('cancel');
  }
}

class StudyReminderController extends ChangeNotifier {
  static const _enabledKey = 'recall_study_reminder_enabled';
  static const _hourKey = 'recall_study_reminder_hour';
  static const _minuteKey = 'recall_study_reminder_minute';
  static const defaultHour = 19;
  static const defaultMinute = 0;

  final StudyReminderPlatform platform;
  final Future<SharedPreferences> Function() _prefsLoader;
  final DateTime Function() clock;
  String? _ownerId;
  String? _ownerKey;
  int _ownerGeneration = 0;
  int _dueChanges = 0;
  Future<void>? _nativeOwnerUpdate;
  int? _dueCount;
  DateTime? _dueCountUpdatedAt;
  DateTime? _lastReviewedAt;
  bool _reviewActivityKnown = false;
  bool _initialized = false;
  Timer? _dayBoundaryTimer;
  Future<void> _operationTail = Future<void>.value();
  String? _lastAppliedSignature;
  bool _disposed = false;

  StudyReminderSettings _value = const StudyReminderSettings(
    enabled: false,
    hour: defaultHour,
    minute: defaultMinute,
  );

  StudyReminderController({
    this.platform = const MethodChannelStudyReminderPlatform(),
    Future<SharedPreferences> Function()? prefsLoader,
    DateTime Function()? clock,
  }) : _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
       clock = clock ?? DateTime.now;

  StudyReminderSettings get value => _value;

  Future<void> openNotificationSettings() =>
      platform.openNotificationSettings();

  Future<void> initialize({String? ownerId, bool apply = true}) {
    if (_disposed || (_initialized && _ownerId == ownerId)) {
      return Future<void>.value();
    }
    _selectOwner(ownerId);
    final generation = _ownerGeneration;
    final ownerUpdate = apply ? _recordNativeOwner() : Future<void>.value();
    ownerUpdate.ignore();
    return _enqueue(() async {
      await ownerUpdate;
      if (!_isCurrent(generation) || _initialized) return;
      if (ownerId == null) {
        if (apply) await platform.cancel();
      } else {
        final prefs = await _prefsLoader();
        if (!_isCurrent(generation)) return;
        final enabled = prefs.get(_key(_enabledKey, ownerId));
        final hour = prefs.get(_key(_hourKey, ownerId));
        final minute = prefs.get(_key(_minuteKey, ownerId));
        final settings = StudyReminderSettings(
          enabled: enabled is bool ? enabled : false,
          hour: (hour is int ? hour : defaultHour).clamp(0, 23),
          minute: (minute is int ? minute : defaultMinute).clamp(0, 59),
        );
        if (apply) {
          if (settings.enabled) {
            await _applyEligibility(settings: settings, force: true);
          } else {
            await platform.cancel();
          }
        }
        if (!_isCurrent(generation)) return;
        _value = settings;
      }
      if (!_isCurrent(generation)) return;
      _initialized = true;
      notifyListeners();
    });
  }

  /// Starts the native owner update immediately and waits for its receipt.
  /// Account setup can start after it has safely forgotten the old count.
  Future<void> recordOwner(String ownerId) {
    if (_disposed) return Future<void>.value();
    _selectOwner(ownerId);
    return _recordNativeOwner();
  }

  /// Auth callers await this before the SDK can publish a replacement session.
  /// The existing alarm can still deliver generic copy while auth is uncertain.
  Future<void> invalidateOwner() {
    if (_disposed) return Future<void>.value();
    _selectOwner(null);
    return _recordNativeOwner();
  }

  /// Hold the persisted count unknown until all overlapping review changes
  /// finish and their state notifications have passed through the queue.
  Future<void> withDueChange(Future<void> Function() change) async {
    _dueChanges++;
    var completed = false;
    try {
      await _enqueue(() async {
        _forgetCount();
        await platform.invalidateCount();
      });
      await change();
      completed = true;
    } finally {
      await _enqueue(() async {
        if (!completed) _forgetCount();
        _dueChanges--;
        if (_dueChanges == 0 && completed && _initialized && !_disposed) {
          // The review already committed. A failed replacement must leave the
          // alarm generic without turning it into a failed rating or sync.
          try {
            await _applyEligibility(force: true);
          } catch (_) {}
        }
      });
    }
  }

  void _forgetCount() {
    _dueCount = null;
    _dueCountUpdatedAt = null;
    _lastAppliedSignature = null;
  }

  Future<void> _recordNativeOwner() async {
    final update = _nativeOwnerUpdate ??= platform.setOwner(_ownerKey);
    try {
      await update;
    } catch (_) {
      if (identical(_nativeOwnerUpdate, update)) _nativeOwnerUpdate = null;
      rethrow;
    }
  }

  void _selectOwner(String? ownerId) {
    if (_ownerGeneration != 0 && _ownerId == ownerId) return;
    _ownerGeneration++;
    _nativeOwnerUpdate = null;
    _initialized = false;
    _dayBoundaryTimer?.cancel();
    _dayBoundaryTimer = null;
    _ownerId = ownerId;
    // Android only needs a per-session equality check. It never receives an
    // account identifier or a token that can authenticate to the service.
    final random = ownerId == null ? null : Random.secure();
    _ownerKey = random == null
        ? null
        : List.generate(
            16,
            (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
          ).join();
    _forgetCount();
    _lastReviewedAt = null;
    _reviewActivityKnown = false;
    _value = const StudyReminderSettings(
      enabled: false,
      hour: defaultHour,
      minute: defaultMinute,
    );
  }

  bool _isCurrent(int generation) =>
      !_disposed && _ownerGeneration == generation;

  Future<void> activateOwner(String ownerId) => initialize(ownerId: ownerId);

  Future<void> releaseOwner() => initialize();

  Future<bool> setEnabled(bool enabled) {
    final generation = _ownerGeneration;
    return _enqueue(() => _setEnabled(enabled, generation));
  }

  Future<bool> _setEnabled(bool enabled, int generation) async {
    if (!_isCurrent(generation)) return false;
    final ownerId = _requireOwner();
    final allowed = !enabled || await platform.requestPermission();
    if (!_isCurrent(generation)) return false;
    if (!allowed) {
      _lastAppliedSignature = null;
      await platform.apply(
        _value.copyWith(enabled: false),
        dueCount: null,
        studiedToday: true,
        ownerKey: _ownerKey,
      );
      return false;
    }
    await _commit(_value.copyWith(enabled: enabled), ownerId, generation);
    return _isCurrent(generation);
  }

  Future<void> setTime({required int hour, required int minute}) {
    final generation = _ownerGeneration;
    return _enqueue(() async {
      if (!_isCurrent(generation)) return;
      final ownerId = _requireOwner();
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
        throw RangeError('Reminder time must be a valid local time.');
      }
      await _commit(
        _value.copyWith(hour: hour, minute: minute),
        ownerId,
        generation,
      );
    });
  }

  /// Stops account-scoped delivery without erasing the user's preference.
  /// A later sign-in re-applies the saved setting during initialization.
  Future<void> cancelPending() {
    final generation = _ownerGeneration;
    return _enqueue(() async {
      if (!_isCurrent(generation)) return;
      _lastAppliedSignature = null;
      await platform.cancel();
    });
  }

  /// Reconciles the account's preference with the privacy-safe study signals.
  /// Android keeps the alarm armed and checks count freshness at delivery.
  /// Missing or stale data permits a generic nudge. Known study activity
  /// suppresses today without removing tomorrow.
  Future<void> reconcile({
    required int? dueCount,
    required DateTime? lastReviewedAt,
    required bool reviewActivityKnown,
    DateTime? dueCountUpdatedAt,
    required String ownerId,
    bool force = false,
  }) {
    final generation = _ownerGeneration;
    return _enqueue(() async {
      if (!_isCurrent(generation) || !_initialized || ownerId != _ownerId) {
        return;
      }
      _dueCount = dueCount;
      _dueCountUpdatedAt = dueCountUpdatedAt;
      _lastReviewedAt = lastReviewedAt;
      _reviewActivityKnown = reviewActivityKnown;
      await _applyEligibility(force: force);
      if (_isCurrent(generation)) _armDayBoundaryTimer();
    });
  }

  String _requireOwner() {
    final ownerId = _ownerId;
    if (!_initialized || ownerId == null) {
      throw StateError('A signed-in owner is required.');
    }
    return ownerId;
  }

  String _key(String base, String ownerId) => '$base:$ownerId';

  Future<void> _commit(
    StudyReminderSettings next,
    String ownerId,
    int generation,
  ) async {
    // Apply first. If native delivery fails, don't persist a setting the app
    // could misleadingly show as active. Ineligible enabled preferences are
    // retained while the pending request is cancelled.
    await _applyEligibility(settings: next, force: true);
    if (_ownerGeneration != generation) return;
    SharedPreferences? prefs;
    try {
      prefs = await _prefsLoader();
      if (_ownerGeneration != generation) return;
      final saved = await Future.wait([
        prefs.setBool(_key(_enabledKey, ownerId), next.enabled),
        prefs.setInt(_key(_hourKey, ownerId), next.hour),
        prefs.setInt(_key(_minuteKey, ownerId), next.minute),
      ]);
      if (saved.any((result) => !result)) {
        throw StateError('Reminder settings were not saved.');
      }
    } catch (_) {
      if (_ownerGeneration != generation) rethrow;
      _lastAppliedSignature = null;
      // Native apply already ran. A failed save must not leave an alarm for
      // a change the caller will report as failed. Retry remains possible.
      try {
        await platform.cancel();
      } catch (_) {
        // Preserve the original storage error.
      }
      try {
        // SharedPreferences caches even refused writes optimistically.
        await prefs?.reload();
      } catch (_) {
        // Preserve the original storage error if readback is unavailable.
      }
      rethrow;
    }
    if (_ownerGeneration != generation) return;
    _value = next;
    _armDayBoundaryTimer();
    notifyListeners();
  }

  Future<void> _applyEligibility({
    StudyReminderSettings? settings,
    required bool force,
  }) async {
    final generation = _ownerGeneration;
    final next = settings ?? _value;
    if (!next.enabled && settings == null) return;
    final now = clock().toLocal();
    final studiedToday =
        _reviewActivityKnown &&
        _lastReviewedAt != null &&
        StudyDay.contains(_lastReviewedAt!, now);
    final updatedAt = _dueCountUpdatedAt;
    final fresh =
        updatedAt != null &&
        !updatedAt.isAfter(now) &&
        now.difference(updatedAt) < const Duration(hours: 12) &&
        StudyDay.contains(updatedAt, now);
    final dueCount = fresh && _dueChanges == 0 ? _dueCount : null;
    final signature = [
      next.enabled,
      next.hour,
      next.minute,
      dueCount,
      updatedAt,
      _reviewActivityKnown,
      studiedToday,
      now.year,
      now.month,
      now.day,
      now.timeZoneOffset.inMinutes,
    ].join(':');
    if (!force && signature == _lastAppliedSignature) return;

    try {
      await platform.apply(
        next,
        dueCount: next.enabled ? dueCount : null,
        studiedToday: studiedToday,
        dueCountUpdatedAt: next.enabled && dueCount != null ? updatedAt : null,
        ownerKey: _ownerKey,
      );
      if (_isCurrent(generation)) _lastAppliedSignature = signature;
    } catch (_) {
      if (_isCurrent(generation)) _lastAppliedSignature = null;
      rethrow;
    }
  }

  void _armDayBoundaryTimer() {
    _dayBoundaryTimer?.cancel();
    // Native apply or preference persistence can finish after disposal.
    final ownerId = _ownerId;
    if (_disposed || ownerId == null) return;
    final now = clock().toLocal();
    final tomorrow = StudyDay.end(now);
    final delay = tomorrow.difference(now) + const Duration(milliseconds: 1);
    _dayBoundaryTimer = Timer(delay, () {
      _dayBoundaryTimer = null;
      reconcile(
        dueCount: _dueCount,
        dueCountUpdatedAt: _dueCountUpdatedAt,
        ownerId: ownerId,
        lastReviewedAt: _lastReviewedAt,
        reviewActivityKnown: _reviewActivityKnown,
      ).ignore();
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final run = _operationTail.then((_) => operation());
    _operationTail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _dayBoundaryTimer?.cancel();
    _dayBoundaryTimer = null;
    super.dispose();
  }
}
