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

Future<bool> acquireAndroidDrain() async =>
    await _channel.invokeMethod<bool>('acquireDrain') == true;

Future<void> releaseAndroidDrain() =>
    _channel.invokeMethod<void>('releaseDrain');

Future<T> withAndroidReviewProducer<T>(Future<T> Function() action) async {
  if (!usesAndroidReviewLocks) return action();
  await _channel.invokeMethod<void>('beginReviewProducer');
  try {
    return await action();
  } finally {
    await _channel.invokeMethod<void>('endReviewProducer');
  }
}
