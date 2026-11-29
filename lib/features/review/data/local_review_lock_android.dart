import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('com.german.ankiReview/reviewLocks');

bool get usesAndroidReviewLocks => Platform.isAndroid;

Future<T> withAndroidOutboxLock<T>(Future<T> Function() action) async {
  await _channel.invokeMethod<void>('acquireOutbox');
  try {
    return await action();
  } finally {
    await _channel.invokeMethod<void>('releaseOutbox');
  }
}

Future<int?> acquireAndroidDrain() =>
    _channel.invokeMethod<int>('acquireDrain');

Future<bool> renewAndroidDrain(int token) async =>
    await _channel.invokeMethod<bool>('renewDrain', token) == true;

Future<void> releaseAndroidDrain(int token) =>
    _channel.invokeMethod<void>('releaseDrain', token);

Future<T> withAndroidReviewProducer<T>(Future<T> Function() action) async {
  if (!usesAndroidReviewLocks) return action();
  await _channel.invokeMethod<void>('beginReviewProducer');
  try {
    return await action();
  } finally {
    await _channel.invokeMethod<void>('endReviewProducer');
  }
}
