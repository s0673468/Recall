bool get usesAndroidReviewLocks => false;

Future<T> withAndroidOutboxLock<T>(Future<T> Function() action) => action();

Future<bool> acquireAndroidDrain() => throw UnsupportedError('Android only');

Future<void> releaseAndroidDrain() => throw UnsupportedError('Android only');

Future<T> withAndroidReviewProducer<T>(Future<T> Function() action) => action();
