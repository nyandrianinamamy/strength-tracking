import 'package:flutter_riverpod/flutter_riverpod.dart';

abstract class SyncHook {
  void localStateChanged();
}

class NoopSyncHook implements SyncHook {
  const NoopSyncHook();

  @override
  void localStateChanged() {}
}

final syncHookProvider = Provider<SyncHook>((ref) => const NoopSyncHook());

final clockProvider = Provider<DateTime Function()>(
  (ref) =>
      () => DateTime.now().toUtc(),
);
