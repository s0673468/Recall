bool get usesAndroidReviewLocks => false;

Future<T> withAndroidOutboxLock<T>(Future<T> Function() action) => action();

Future<int?> acquireAndroidDrain() => throw UnsupportedError('Android only');

Future<bool> renewAndroidDrain(int token) =>
    throw UnsupportedError('Android only');

Future<void> releaseAndroidDrain(int token) =>
    throw UnsupportedError('Android only');

Future<T> withAndroidReviewProducer<T>(Future<T> Function() action) => action();
