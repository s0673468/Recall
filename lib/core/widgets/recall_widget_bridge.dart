import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../features/review/application/review_controller.dart';
import '../../features/review/application/review_state.dart';
import '../platform/recall_platform.dart';

/// The complete, deliberately narrow contract shared with native widgets.
///
/// No account identifier, deck name, card content, or review row crosses the
/// App Group boundary. The extension receives only a count and the instant at
/// which Recall last calculated it.
@immutable
class RecallWidgetSnapshot {
  final int dueCount;
  final DateTime updatedAt;

  const RecallWidgetSnapshot({required this.dueCount, required this.updatedAt});

  @override
  bool operator ==(Object other) =>
      other is RecallWidgetSnapshot &&
      other.dueCount == dueCount &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(dueCount, updatedAt);
}

abstract interface class RecallWidgetStore {
  Future<void> update(RecallWidgetSnapshot snapshot);
  Future<void> clear();
}

/// Sends the aggregate snapshot to the native App Group writer.
class MethodChannelRecallWidgetStore implements RecallWidgetStore {
  static const channel = MethodChannel('com.german.ankiReview/widget');

  const MethodChannelRecallWidgetStore();

  bool get _supported => recallRunsAsNativeMobile();

  @override
  Future<void> update(RecallWidgetSnapshot snapshot) async {
    if (!_supported) return;
    await channel.invokeMethod<void>('update', {
      'dueCount': snapshot.dueCount,
      'updatedAtEpochMs': snapshot.updatedAt.millisecondsSinceEpoch,
    });
  }

  @override
  Future<void> clear() async {
    if (!_supported) return;
    await channel.invokeMethod<void>('clear');
  }
}

/// Converts review state into the privacy-safe widget aggregate.
///
/// Writes are deduplicated by count and verified cloud timestamp. A signed-in
/// cold-start or offline-only state does not publish a misleading queue-local
/// count; WidgetKit keeps the previous snapshot and marks it stale instead.
class RecallWidgetPublisher {
  final RecallWidgetStore store;

  int? _lastDueCount;
  DateTime? _lastUpdatedAt;
  _WidgetPublication? _queuedPublication;
  String? _ownerId;
  int _sessionGeneration = 0;
  bool _cleared = false;
  int? _queuedClearGeneration;
  // Session generation whose previous account's count is still on the native
  // widget after a direct account switch; null once cleared or replaced.
  int? _clearOwnerSwitchGeneration;
  bool _signedIn = false;
  Future<void> _pending = Future<void>.value();

  RecallWidgetPublisher({required this.store});

  Future<void> publish({
    required bool signedIn,
    String? ownerId,
    required ReviewState state,
  }) {
    final sessionChanged =
        signedIn != _signedIn ||
        (signedIn && ownerId != null && ownerId != _ownerId);
    // A direct switch from one signed-in account to another (no signed-out
    // state in between). The native widget still shows the previous owner's
    // count, which must not stand in for the new owner's unknown count.
    final ownerSwitched =
        signedIn &&
        _signedIn &&
        _ownerId != null &&
        ownerId != null &&
        ownerId != _ownerId;
    if (sessionChanged) {
      _sessionGeneration++;
      _lastDueCount = null;
      _lastUpdatedAt = null;
      _clearOwnerSwitchGeneration = ownerSwitched ? _sessionGeneration : null;
    }
    _signedIn = signedIn;
    _ownerId = signedIn ? ownerId : null;
    if (!signedIn) {
      final generation = _sessionGeneration;
      if (_cleared || _queuedClearGeneration == generation) return _pending;
      _lastDueCount = null;
      _lastUpdatedAt = null;
      return _clear(generation);
    }

    _cleared = false;
    final dueCount = state.globalDueCount;
    final updatedAt = state.globalDueUpdatedAt;
    if (dueCount == null || updatedAt == null) {
      // Unknown is never shown as a number: withdraw the previous account's
      // count until this account's first verified count arrives. A cold start
      // (no previous owner in this process) keeps the stale-marked snapshot.
      final generation = _sessionGeneration;
      if (_clearOwnerSwitchGeneration == generation &&
          _queuedClearGeneration != generation) {
        return _clear(generation);
      }
      return _pending;
    }
    // This owner's own count replaces the previous owner's on native.
    _clearOwnerSwitchGeneration = null;
    // A different queued write will replace the last committed count. A
    // return to that count (e.g. rate then Undo) must follow it to native.
    if (_queuedPublication == null &&
        _lastDueCount == dueCount &&
        _lastUpdatedAt == updatedAt) {
      return _pending;
    }
    final snapshot = RecallWidgetSnapshot(
      dueCount: dueCount,
      updatedAt: updatedAt.toUtc(),
    );
    final generation = _sessionGeneration;
    final queued = _queuedPublication;
    if (queued?.snapshot == snapshot && queued?.generation == generation) {
      return _pending;
    }
    final publication = _WidgetPublication(snapshot, generation);
    _queuedPublication = publication;
    return _publishSnapshot(publication);
  }

  Future<void> _publishSnapshot(_WidgetPublication publication) async {
    final snapshot = publication.snapshot;
    final generation = publication.generation;
    try {
      await _enqueue(() => store.update(snapshot));
      if (_signedIn && _sessionGeneration == generation) {
        _lastDueCount = snapshot.dueCount;
        _lastUpdatedAt = snapshot.updatedAt;
      }
    } finally {
      // Equal snapshots can occur on both sides of an intervening update.
      // Only the latest operation owns its pending deduplication marker.
      if (identical(_queuedPublication, publication)) {
        _queuedPublication = null;
      }
    }
  }

  Future<void> _clear(int generation) async {
    _queuedClearGeneration = generation;
    try {
      await _enqueue(store.clear);
      if (_sessionGeneration == generation) {
        if (!_signedIn) _cleared = true;
        if (_clearOwnerSwitchGeneration == generation) {
          _clearOwnerSwitchGeneration = null;
        }
      }
    } finally {
      // A failed clear must be retryable on the next publication.
      if (_queuedClearGeneration == generation) {
        _queuedClearGeneration = null;
      }
    }
  }

  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _pending.then((_) => operation());
    // Report this operation's error to its caller, but heal the internal tail
    // so a transient channel/App Group failure cannot suppress later updates.
    _pending = next.then<void>((_) {}, onError: (_, _) {});
    return next;
  }
}

class _WidgetPublication {
  final RecallWidgetSnapshot snapshot;
  final int generation;

  const _WidgetPublication(this.snapshot, this.generation);
}

/// Keeps native widgets current for network and offline/cached queue changes.
class RecallWidgetBridge extends StatefulWidget {
  final ReviewController controller;
  final Widget child;
  final RecallWidgetStore store;

  const RecallWidgetBridge({
    super.key,
    required this.controller,
    required this.child,
    this.store = const MethodChannelRecallWidgetStore(),
  });

  @override
  State<RecallWidgetBridge> createState() => _RecallWidgetBridgeState();
}

class _RecallWidgetBridgeState extends State<RecallWidgetBridge> {
  late RecallWidgetPublisher _publisher;

  @override
  void initState() {
    super.initState();
    _publisher = RecallWidgetPublisher(store: widget.store);
    widget.controller.addListener(_publish);
    _publish();
  }

  @override
  void didUpdateWidget(covariant RecallWidgetBridge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.store != widget.store) {
      oldWidget.controller.removeListener(_publish);
      _publisher = RecallWidgetPublisher(store: widget.store);
      widget.controller.addListener(_publish);
      _publish();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_publish);
    super.dispose();
  }

  void _publish() {
    final owner = widget.controller.currentUser;
    unawaited(
      _publisher
          .publish(
            signedIn: owner != null,
            ownerId: owner?.id,
            state: widget.controller.state,
          )
          .catchError((Object error, StackTrace stackTrace) {
            FlutterError.reportError(
              FlutterErrorDetails(
                exception: error,
                stack: stackTrace,
                library: 'recall widget bridge',
                context: ErrorDescription('publishing the due-count snapshot'),
              ),
            );
          }),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
