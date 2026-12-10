enum CloudAccountStatus {
  available,
  noAccount,
  restricted,
  temporarilyUnavailable,
  couldNotDetermine,
}

class CloudSnapshot {
  const CloudSnapshot({required this.json, required this.changeTag});

  final String json;
  final String changeTag;
}

/// Thrown by [CloudStore.save] when the server record changed since
/// [changeTag] was read. Carries the current server record.
class CloudConflict implements Exception {
  const CloudConflict(this.server);

  final CloudSnapshot server;

  @override
  String toString() => 'CloudConflict(serverTag: ${server.changeTag})';
}

abstract class CloudStore {
  Future<CloudAccountStatus> accountStatus();

  /// Returns the stored record, or null when none exists.
  Future<CloudSnapshot?> fetch();

  /// Saves [json] and returns the new change tag. Throws [CloudConflict]
  /// when [changeTag] does not match the server record.
  Future<String> save(String json, {String? changeTag});
}
