import 'dart:async';

import 'local_review_lock_android_stub.dart'
    if (dart.library.io) 'local_review_lock_android.dart'
    as android;
import 'local_review_lock_stub.dart'
    if (dart.library.js_interop) 'local_review_lock_web.dart'
    as platform;

final _queues = Expando<_ReviewQueue>();

bool get usesAndroidReviewLocks => android.usesAndroidReviewLocks;

/// Instances sharing a preferences session share a queue. A reconstructed
/// session must not inherit a dead process's suspended write. On web, the
/// platform lock also spans tabs, preventing stale replacements of ACK receipts.
Future<T> withLocalReviewLock<T>(
  Object session,
  Future<T> Function() action, {
  required bool useAndroidLocks,
}) => (_queues[session] ??= _ReviewQueue()).run(
  () => useAndroidLocks ? android.withAndroidOutboxLock(action) : action(),
);

/// A foreground rating can still reconcile an ambiguous storage reply
/// after its short outbox write lock is released. A worker must not consume
/// that same record before the foreground producer settles its outcome.
Future<T> withLocalReviewProducer<T>(Future<T> Function() action) =>
    android.withAndroidReviewProducer(action);

/// Android shares this lease across its foreground and headless engines.
/// The web keeps its existing cross-tab acknowledgement and replay contract.
Future<T?> withLocalReviewDrain<T>(
  Future<T?> Function(ReviewDrainLease) action, {
  required bool useAndroidLocks,
}) async {
  final lease = ReviewDrainLease._(useAndroidLocks);
  if (!useAndroidLocks) return action(lease);
  if (!await android.acquireAndroidDrain()) return null;
  try {
    return await action(lease);
  } finally {
    final transport = lease._transport;
    if (transport == null) {
      await android.releaseAndroidDrain();
    } else {
      // Return control to the UI on timeout, but no second Android drain
      // starts until the underlying request settles or its engine dies.
      unawaited(
        transport
            .then((_) => android.releaseAndroidDrain())
            .catchError((Object _) {}),
      );
    }
  }
}

class ReviewDrainLease {
  ReviewDrainLease._(this._useAndroidLocks);

  final bool _useAndroidLocks;
  bool get isAndroid => _useAndroidLocks;

  Future<void>? _transport;

  void waitForTransport(Future<int?> send) {
    if (_useAndroidLocks) {
      _transport = send.then<void>((_) {}, onError: (Object _) {});
    }
  }
}

class _ReviewQueue {
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final run = (_tail ?? Future<void>.value()).then(
      (_) => platform.withPlatformReviewLock(action),
    );
    late final Future<void> tail;
    final completed = run.then<T>(
      (value) {
        if (identical(_tail, tail)) _tail = null;
        return value;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_tail, tail)) _tail = null;
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    // Release settled futures so the queue never retains a drained test Zone.
    tail = completed.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    _tail = tail;
    return completed;
  }
}
