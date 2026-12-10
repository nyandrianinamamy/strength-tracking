import 'package:flutter/services.dart';

import 'cloud_store.dart';

/// [CloudStore] backed by the native CloudKit store in
/// `ios/Runner/CloudKitStore.swift`.
class CloudKitStore implements CloudStore {
  const CloudKitStore({
    MethodChannel channel = const MethodChannel('dev.mamy_r.kotrana/cloudkit'),
  }) : _channel = channel;

  final MethodChannel _channel;

  @override
  Future<CloudAccountStatus> accountStatus() async {
    final name = await _channel.invokeMethod<String>('accountStatus');
    return CloudAccountStatus.values.firstWhere(
      (status) => status.name == name,
      orElse: () => CloudAccountStatus.couldNotDetermine,
    );
  }

  @override
  Future<CloudSnapshot?> fetch() async {
    final map = await _channel.invokeMapMethod<String, Object?>('fetch');
    return map == null ? null : _snapshot(map);
  }

  @override
  Future<String> save(String json, {String? changeTag}) async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>('save', {
        'json': json,
        'changeTag': changeTag,
      });
      return map!['changeTag']! as String;
    } on PlatformException catch (error) {
      final details = error.details;
      if (error.code == 'conflict' && details is Map) {
        throw CloudConflict(_snapshot(details));
      }
      rethrow;
    }
  }

  static CloudSnapshot _snapshot(Map<Object?, Object?> map) => CloudSnapshot(
    json: map['json']! as String,
    changeTag: map['changeTag']! as String,
  );
}
