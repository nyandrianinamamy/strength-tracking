import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/core/app_bootstrap.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/models/exercise.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';

import '../features/migration/fake_legacy_cloud_source.dart';
import '../features/sync/fake_cloud_store.dart';

const localKey = 'strength_training_tracker_state_v1';
const tagKey = ICloudSyncService.lastSyncedTagKey;
const dirtyKey = ICloudSyncService.localDirtyKey;
final now = DateTime.utc(2026, 12, 10, 12);

String enc(AppState state) => jsonEncode(state.toJson());

AppState savedLocal(SharedPreferences prefs) => AppState.fromJson(
  jsonDecode(prefs.getString(localKey)!) as Map<String, dynamic>,
);

/// [FakeCloudStore] whose fetch never completes.
class HangingCloudStore extends FakeCloudStore {
  @override
  Future<CloudSnapshot?> fetch() {
    fetchCount++;
    return Completer<CloudSnapshot?>().future;
  }
}

/// [FakeCloudStore] whose fetch waits until [release] is called.
class GatedFetchCloudStore extends FakeCloudStore {
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<CloudSnapshot?> fetch() async {
    fetchCount++;
    await _gate.future;
    return record;
  }
}

void main() {
  late FakeCloudStore cloud;
  late FakeLegacyCloudSource legacy;

  Future<SharedPreferences> prefsWith(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    return SharedPreferences.getInstance();
  }

  Future<AppBootstrapResult> boot(
    SharedPreferences prefs, {
    CloudStore? store,
    Duration timeout = const Duration(seconds: 10),
  }) => initializeApp(
    prefs: prefs,
    cloudStore: store ?? cloud,
    legacy: legacy,
    clock: () => now,
    initialFetchTimeout: timeout,
  );

  setUp(() {
    cloud = FakeCloudStore();
    legacy = FakeLegacyCloudSource(signedIn: false);
  });

  test('fresh install, iCloud has data → initialState is iCloud data, '
      'icloud_last_synced_tag persisted', () async {
    final prefs = await prefsWith({});
    final remote = AppState.empty().copyWith(
      userName: 'From iCloud',
      modifiedAt: DateTime.utc(2026, 11, 1),
    );
    cloud.externalWrite(enc(remote));

    final result = await boot(prefs);

    expect(result.initialState.userName, 'From iCloud');
    expect(result.initialState.modifiedAt, remote.modifiedAt);
    expect(prefs.getString(tagKey), cloud.record!.changeTag);
    expect(savedLocal(prefs).userName, 'From iCloud');
    expect(result.legacyRestoreRequired, isFalse);
  });

  test(
    'fresh install, iCloud empty → initialState never written (onboarding)',
    () async {
      final prefs = await prefsWith({});

      final result = await boot(prefs);

      expect(cloud.fetchCount, 1);
      expect(result.initialState.isNeverWritten, isTrue);
      expect(result.initialState.userName, isEmpty);
      expect(result.legacyRestoreRequired, isFalse);
    },
  );

  test('fresh install, iCloud unavailable → no fetch, onboarding', () async {
    final prefs = await prefsWith({});
    cloud.accountStatusResult = CloudAccountStatus.noAccount;
    cloud.externalWrite(enc(AppState.empty().copyWith(userName: 'x')));

    final result = await boot(prefs);

    expect(cloud.fetchCount, 0);
    expect(result.initialState.isNeverWritten, isTrue);
  });

  test(
    'fresh install, fetch exceeds timeout → continues with local, no synced tag',
    () async {
      final prefs = await prefsWith({});
      final store = HangingCloudStore();

      final result = await boot(
        prefs,
        store: store,
        timeout: const Duration(milliseconds: 50),
      );

      expect(store.fetchCount, 1);
      expect(result.initialState.isNeverWritten, isTrue);
      expect(prefs.getString(tagKey), isNull);
    },
  );

  test('fetch completing after the timeout lands in the controller', () async {
    final prefs = await prefsWith({});
    final store = GatedFetchCloudStore();
    final remote = AppState.empty().copyWith(
      userName: 'Late iCloud',
      modifiedAt: DateTime.utc(2026, 11, 1),
    );
    store.externalWrite(enc(remote));

    final result = await boot(
      prefs,
      store: store,
      timeout: const Duration(milliseconds: 20),
    );
    expect(result.initialState.isNeverWritten, isTrue);
    final container = buildContainer(result);
    addTearDown(container.dispose);

    store.release();
    await result.syncService.pull();

    final state = container.read(appStateControllerProvider);
    expect(state.userName, 'Late iCloud');
    expect(state.modifiedAt, remote.modifiedAt);
    expect(prefs.getString(tagKey), store.record!.changeTag);
  });

  test('existing local data loads without waiting on iCloud', () async {
    final local = AppState.empty().copyWith(
      userName: 'Local',
      modifiedAt: DateTime.utc(2026, 10, 1),
    );
    final prefs = await prefsWith({localKey: enc(local)});
    cloud.externalWrite(enc(AppState.empty().copyWith(userName: 'Remote')));

    final result = await boot(prefs);

    expect(cloud.fetchCount, 0);
    expect(result.initialState.userName, 'Local');
  });

  test('legacy migrated → state saved to local storage', () async {
    final prefs = await prefsWith({});
    legacy = FakeLegacyCloudSource(
      state: AppState.empty().copyWith(userName: 'Firestore user'),
    );
    // An unrelated iCloud record must not be taken during bootstrap.
    cloud.externalWrite(
      enc(
        AppState.empty().copyWith(
          userName: 'Unrelated',
          modifiedAt: DateTime.utc(2026, 11, 1),
        ),
      ),
    );

    final result = await boot(prefs);

    expect(result.initialState.userName, 'Firestore user');
    expect(result.initialState.legacyFirebaseUid, fakeLegacyUid);
    expect(result.initialState.modifiedAt, now);
    expect(savedLocal(prefs).userName, 'Firestore user');
    expect(savedLocal(prefs).legacyFirebaseUid, fakeLegacyUid);
    expect(prefs.getString(legacyMigrationFlagKey), 'done');
    expect(prefs.getString(tagKey), isNull);
    expect(prefs.getBool(dirtyKey), isTrue);
    expect(result.legacyRestoreRequired, isFalse);
  });

  test(
    'legacy migrated on a device with a synced tag → marked dirty and pushed',
    () async {
      final prefs = await prefsWith({});
      legacy = FakeLegacyCloudSource(
        state: AppState.empty().copyWith(userName: 'Firestore user'),
      );
      cloud.externalWrite(
        enc(
          AppState.empty().copyWith(
            userName: 'Earlier sync',
            modifiedAt: DateTime.utc(2026, 11, 1),
          ),
        ),
      );
      await prefs.setString(tagKey, cloud.record!.changeTag);

      final result = await boot(prefs);
      expect(prefs.getBool(dirtyKey), isTrue);

      final container = buildContainer(result);
      addTearDown(container.dispose);
      await container.read(iCloudSyncServiceProvider).pull();

      final pushed = AppState.fromJson(
        jsonDecode(cloud.record!.json) as Map<String, dynamic>,
      );
      expect(pushed.userName, 'Firestore user');
      expect(prefs.getBool(dirtyKey), isFalse);
    },
  );

  test('legacy failed with empty local → legacyRestoreRequired true', () async {
    final prefs = await prefsWith({});
    legacy = FakeLegacyCloudSource()..fetchError = Exception('offline');

    final result = await boot(prefs);

    expect(result.legacyRestoreRequired, isTrue);
    expect(result.initialState.isNeverWritten, isTrue);
    expect(prefs.getString(legacyMigrationFlagKey), isNull);
    expect(legacy.signOutCount, 0);
  });

  test('legacy failed, never-written local, unrelated iCloud record → no pull, '
      'legacyRestoreRequired true, no synced tag', () async {
    final prefs = await prefsWith({});
    legacy = FakeLegacyCloudSource()..fetchError = Exception('offline');
    cloud.externalWrite(
      enc(
        AppState.empty().copyWith(
          userName: 'Unrelated',
          modifiedAt: DateTime.utc(2026, 11, 1),
        ),
      ),
    );

    final result = await boot(prefs);

    expect(cloud.fetchCount, 0);
    expect(result.legacyRestoreRequired, isTrue);
    expect(result.initialState.isNeverWritten, isTrue);
    expect(prefs.getString(tagKey), isNull);
  });

  test('legacy throwing from initialize counts as failed', () async {
    final prefs = await prefsWith({});
    legacy = FakeLegacyCloudSource()..initializeError = Exception('no init');

    final result = await boot(prefs);

    expect(result.legacyRestoreRequired, isTrue);
  });

  test('legacy failed with non-empty local → legacyRestoreRequired false, '
      'local used', () async {
    final local = AppState.empty().copyWith(
      userName: 'Local',
      modifiedAt: DateTime.utc(2026, 10, 1),
    );
    final prefs = await prefsWith({localKey: enc(local)});
    legacy = FakeLegacyCloudSource()..fetchError = Exception('offline');

    final result = await boot(prefs);

    expect(result.legacyRestoreRequired, isFalse);
    expect(result.initialState.userName, 'Local');
    expect(prefs.getString(legacyMigrationFlagKey), isNull);
  });

  test('migrateMuscleNames still applied', () async {
    final local = AppState.empty().copyWith(
      userName: 'Local',
      modifiedAt: DateTime.utc(2026, 10, 1),
      exercises: [
        const Exercise(
          id: 'e1',
          name: 'Row',
          primaryMuscles: ['Back'],
          secondaryMuscles: ['Arms'],
          equipment: [],
          instructions: '',
          archived: false,
        ),
      ],
    );
    final prefs = await prefsWith({localKey: enc(local)});

    final result = await boot(prefs);

    final exercise = result.initialState.exercises.single;
    expect(exercise.primaryMuscles, ['Upper Back', 'Trapezius']);
    expect(exercise.secondaryMuscles, ['Biceps', 'Triceps']);
    expect(savedLocal(prefs).exercises.single.primaryMuscles, [
      'Upper Back',
      'Trapezius',
    ]);
  });

  test(
    'buildContainer wires the bootstrap sync service to the controller',
    () async {
      final local = AppState.empty().copyWith(
        userName: 'Local',
        modifiedAt: DateTime.utc(2026, 10, 1),
      );
      final prefs = await prefsWith({localKey: enc(local)});
      final result = await boot(prefs);
      final container = buildContainer(result);
      addTearDown(container.dispose);

      final service = container.read(iCloudSyncServiceProvider);
      expect(identical(service, result.syncService), isTrue);
      expect(identical(container.read(syncHookProvider), service), isTrue);
      expect(identical(container.read(cloudStoreProvider), cloud), isTrue);
      expect(container.read(legacyRestoreRequiredProvider), isFalse);

      final remote = AppState.empty().copyWith(
        userName: 'Remote',
        modifiedAt: DateTime.utc(2026, 11, 1),
      );
      cloud.externalWrite(enc(remote));
      await service.pull();

      final state = container.read(appStateControllerProvider);
      expect(state.userName, 'Remote');
      expect(state.modifiedAt, remote.modifiedAt);
      expect(prefs.getBool(dirtyKey) ?? false, isFalse);
      expect(prefs.getString(tagKey), cloud.record!.changeTag);
    },
  );

  test('buildContainer exposes legacyRestoreRequired', () async {
    final prefs = await prefsWith({});
    legacy = FakeLegacyCloudSource()..fetchError = Exception('offline');
    final result = await boot(prefs);
    final container = buildContainer(result);
    addTearDown(container.dispose);

    expect(container.read(legacyRestoreRequiredProvider), isTrue);
  });
}
