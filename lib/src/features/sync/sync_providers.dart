import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) =>
      throw UnimplementedError('sharedPreferencesProvider must be overridden'),
);

final cloudStoreProvider = Provider<CloudStore>(
  (ref) => throw UnimplementedError('cloudStoreProvider must be overridden'),
);

final legacySourceProvider = Provider<LegacyCloudSource>(
  (ref) => throw UnimplementedError('legacySourceProvider must be overridden'),
);

/// The app's sync engine. Bootstrap overrides it with the instance it already
/// used for the first-launch fetch.
final iCloudSyncServiceProvider = Provider<ICloudSyncService>((ref) {
  final service = ICloudSyncService(
    store: ref.watch(cloudStoreProvider),
    prefs: ref.watch(sharedPreferencesProvider),
    readLocal: () => ref.read(appStateControllerProvider),
    applyRemote: ref.read(appStateControllerProvider.notifier).applySyncedState,
    clock: ref.watch(clockProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Mirrors [ICloudSyncService.status].
final syncStatusProvider = Provider<SyncStatus>((ref) {
  final status = ref.watch(iCloudSyncServiceProvider).status;
  void onChange() => ref.invalidateSelf();
  status.addListener(onChange);
  ref.onDispose(() => status.removeListener(onChange));
  return status.value;
});

/// True while the legacy migration failed and there is no local data, so the
/// app shows the restore screen instead of onboarding.
final legacyRestoreRequiredProvider = StateProvider<bool>((ref) => false);
