import 'dart:async';

import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';

/// In-memory [CloudStore] with an incrementing change tag. Saves with a
/// stale tag throw [CloudConflict], like CloudKit's ifServerRecordUnchanged.
class FakeCloudStore implements CloudStore {
  CloudAccountStatus accountStatusResult = CloudAccountStatus.available;
  CloudSnapshot? record;
  int fetchCount = 0;
  int saveCount = 0;
  final List<String?> saveTags = [];

  /// When set, each save waits on it before doing anything.
  Completer<void>? saveGate;

  int _nextTag = 1;
  final List<Object> _queuedSaveFailures = [];

  /// Queues [error] to be thrown by the next save. Repeated calls queue
  /// further failures.
  void failNextSaveWith(Object error) => _queuedSaveFailures.add(error);

  /// Simulates another device writing the record.
  void externalWrite(String json) {
    record = CloudSnapshot(json: json, changeTag: _bumpTag());
  }

  String _bumpTag() => 'tag-${_nextTag++}';

  @override
  Future<CloudAccountStatus> accountStatus() async => accountStatusResult;

  @override
  Future<CloudSnapshot?> fetch() async {
    fetchCount++;
    return record;
  }

  @override
  Future<String> save(String json, {String? changeTag}) async {
    saveCount++;
    saveTags.add(changeTag);
    final gate = saveGate;
    if (gate != null) await gate.future;
    if (_queuedSaveFailures.isNotEmpty) {
      throw _queuedSaveFailures.removeAt(0);
    }
    final current = record;
    if (current != null && current.changeTag != changeTag) {
      throw CloudConflict(current);
    }
    final tag = _bumpTag();
    record = CloudSnapshot(json: json, changeTag: tag);
    return tag;
  }
}
