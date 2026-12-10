import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';

import '../sync/fake_cloud_store.dart';
import 'fake_legacy_cloud_source.dart';

const flagKey = 'legacy_firestore_migration_v1';
const uid = fakeLegacyUid;
final now = DateTime.utc(2026, 12, 10, 12);
final iCloudTime = DateTime.utc(2026, 11, 1);

/// [FakeCloudStore] whose reads can throw or never complete.
class ThrowingCloudStore extends FakeCloudStore {
  Object? accountStatusError;
  Object? fetchError;
  bool accountStatusHangs = false;
  bool fetchHangs = false;

  @override
  Future<CloudAccountStatus> accountStatus() async {
    if (accountStatusHangs) return Completer<CloudAccountStatus>().future;
    final error = accountStatusError;
    if (error != null) throw error;
    return super.accountStatus();
  }

  @override
  Future<CloudSnapshot?> fetch() async {
    if (fetchHangs) {
      fetchCount++;
      return Completer<CloudSnapshot?>().future;
    }
    final error = fetchError;
    if (error != null) {
      fetchCount++;
      throw error;
    }
    return super.fetch();
  }
}

String enc(AppState state) => jsonEncode(state.toJson());

/// Prefs that record the dirty flag at the moment the migration flag is set.
class RecordingPrefs implements SharedPreferences {
  RecordingPrefs(this._inner);

  final SharedPreferences _inner;
  bool? dirtyWhenFlagSet;
  bool flagWritten = false;

  @override
  String? getString(String key) => _inner.getString(key);

  @override
  bool? getBool(String key) => _inner.getBool(key);

  @override
  Future<bool> setString(String key, String value) {
    if (key == flagKey) {
      flagWritten = true;
      dirtyWhenFlagSet = _inner.getBool('icloud_local_dirty');
    }
    return _inner.setString(key, value);
  }

  @override
  Future<bool> setBool(String key, bool value) => _inner.setBool(key, value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late SharedPreferences prefs;
  late FakeLegacyCloudSource legacy;
  late ThrowingCloudStore cloud;
  late AppState local;
  late List<AppState> saved;
  late List<String> callLog;
  Object? saveLocalError;
  String? flagAtSave;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    callLog = [];
    legacy = FakeLegacyCloudSource()
      ..prefsToObserve = prefs
      ..callLog = callLog;
    cloud = ThrowingCloudStore();
    local = AppState.empty().copyWith(userName: 'Local user');
    saved = [];
    saveLocalError = null;
    flagAtSave = null;
  });

  Future<void> saveLocal(AppState state) async {
    callLog.add('saveLocal');
    flagAtSave = prefs.getString(flagKey);
    final error = saveLocalError;
    if (error != null) throw error;
    saved.add(state);
  }

  Future<({LegacyMigrationOutcome outcome, AppState state})> run() =>
      runLegacyMigration(
        prefs: prefs,
        legacy: legacy,
        cloud: cloud,
        local: local,
        clock: () => now,
        saveLocal: saveLocal,
      );

  void expectMigrated(
    ({LegacyMigrationOutcome outcome, AppState state}) result,
  ) {
    expect(result.outcome, LegacyMigrationOutcome.migrated);
    expect(result.state.userName, 'Firestore user');
    expect(result.state.legacyFirebaseUid, uid);
    expect(result.state.modifiedAt, now);
    expect(prefs.getString(flagKey), 'done');
    expect(legacy.signOutCount, 1);
    expect(cloud.saveCount, 0);
    expect(saved, hasLength(1));
    expect(identical(saved.single, result.state), isTrue);
  }

  void expectFailed(({LegacyMigrationOutcome outcome, AppState state}) result) {
    expect(result.outcome, LegacyMigrationOutcome.failed);
    expect(identical(result.state, local), isTrue);
    expect(prefs.getString(flagKey), isNull);
    expect(legacy.signOutCount, 0);
    expect(cloud.saveCount, 0);
    expect(saved, isEmpty);
  }

  test('flag already done → notNeeded, legacy untouched', () async {
    await prefs.setString(flagKey, 'done');

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.notNeeded);
    expect(identical(result.state, local), isTrue);
    expect(legacy.initializeCount, 0);
    expect(legacy.hasSignedInUserCount, 0);
    expect(legacy.fetchCount, 0);
    expect(legacy.signOutCount, 0);
    expect(cloud.fetchCount, 0);
    expect(cloud.saveCount, 0);
    expect(callLog, isEmpty);
  });

  test('no signed-in user → notNeeded and flag NOT set', () async {
    legacy.signedIn = false;

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.notNeeded);
    expect(identical(result.state, local), isTrue);
    expect(prefs.getString(flagKey), isNull);
    expect(legacy.fetchCount, 0);
    expect(legacy.signOutCount, 0);
    expect(cloud.fetchCount, 0);
    expect(cloud.saveCount, 0);
    expect(callLog, isEmpty);
  });

  test('initialize throws → failed, flag not set, not signed out', () async {
    legacy.initializeError = Exception('firebase init failed');

    final result = await run();

    expectFailed(result);
    expect(legacy.fetchCount, 0);
  });

  test(
    'signed in, fetch throws → failed, flag not set, not signed out',
    () async {
      legacy.fetchError = Exception('offline');

      final result = await run();

      expectFailed(result);
      expect(cloud.fetchCount, 0);
    },
  );

  test('signed in, fetch throws a non-Exception error → failed', () async {
    legacy.fetchError = TypeError();

    final result = await run();

    expectFailed(result);
  });

  test('signed in, no iCloud record → migrated, state = legacy with '
      'legacyFirebaseUid = uid and modifiedAt = clock(), flag set, '
      'signed out', () async {
    final result = await run();

    expectMigrated(result);
    expect(cloud.fetchCount, 1);
  });

  test('migrated state is not isNeverWritten when Firestore JSON has no '
      'modifiedAt', () async {
    final firestoreJson =
        AppState.empty().copyWith(userName: 'Firestore user').toJson()
          ..remove('modifiedAt')
          ..remove('legacyFirebaseUid');
    final firestoreState = AppState.fromJson(firestoreJson);
    expect(firestoreState.isNeverWritten, isTrue);
    legacy.state = firestoreState;

    final result = await run();

    expectMigrated(result);
    expect(result.state.isNeverWritten, isFalse);
  });

  test('signed in, iCloud record with same legacyFirebaseUid → usedICloud, '
      'state = iCloud state, flag set, signed out', () async {
    final remote = AppState.empty().copyWith(
      userName: 'iCloud user',
      modifiedAt: iCloudTime,
      legacyFirebaseUid: uid,
    );
    cloud.externalWrite(enc(remote));

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.usedICloud);
    expect(result.state.toJson(), remote.toJson());
    expect(result.state.modifiedAt, iCloudTime);
    expect(prefs.getString(flagKey), 'done');
    expect(legacy.signOutCount, 1);
    expect(cloud.saveCount, 0);
    expect(saved, hasLength(1));
    expect(saved.single.toJson(), remote.toJson());
  });

  test(
    'signed in, unrelated iCloud record → migrated with Firestore data',
    () async {
      cloud.externalWrite(
        enc(
          AppState.empty().copyWith(
            userName: 'Someone else',
            modifiedAt: iCloudTime,
            legacyFirebaseUid: 'other-uid',
          ),
        ),
      );

      expectMigrated(await run());
    },
  );

  test(
    'signed in, iCloud record without legacyFirebaseUid → migrated',
    () async {
      cloud.externalWrite(
        enc(
          AppState.empty().copyWith(
            userName: 'Fresh iCloud',
            modifiedAt: iCloudTime,
          ),
        ),
      );

      expectMigrated(await run());
    },
  );

  test(
    'signed in, iCloud unavailable → treated as no record (migrated)',
    () async {
      cloud.accountStatusResult = CloudAccountStatus.noAccount;
      cloud.externalWrite(
        enc(AppState.empty().copyWith(legacyFirebaseUid: uid)),
      );

      final result = await run();

      expectMigrated(result);
      expect(cloud.fetchCount, 0);
    },
  );

  test('signed in, unparseable iCloud record → migrated', () async {
    cloud.externalWrite('not json {');

    expectMigrated(await run());
  });

  test('signed in, iCloud record of the wrong JSON shape → migrated', () async {
    cloud.externalWrite('[1, 2, 3]');

    expectMigrated(await run());
  });

  test('signed in, iCloud fetch throws → migrated', () async {
    cloud.fetchError = Exception('network');

    expectMigrated(await run());
  });

  test('signed in, iCloud accountStatus throws → migrated', () async {
    cloud.accountStatusError = Exception('channel');

    expectMigrated(await run());
  });

  test('flag is set before signOut is called', () async {
    await run();

    expect(legacy.flagAtSignOut, 'done');
  });

  test('signOut throws → outcome unchanged and flag still done', () async {
    legacy.signOutError = Exception('sign out failed');

    final result = await run();

    expectMigrated(result);
  });

  test('no Firestore document → notNeeded, local kept, not saved, flag set, '
      'signed out', () async {
    legacy.state = null;
    cloud.externalWrite(enc(AppState.empty().copyWith(legacyFirebaseUid: uid)));

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.notNeeded);
    expect(identical(result.state, local), isTrue);
    expect(saved, isEmpty);
    expect(callLog, ['signOut']);
    expect(prefs.getString(flagKey), 'done');
    expect(legacy.flagAtSignOut, 'done');
    expect(cloud.fetchCount, 0);
    expect(cloud.saveCount, 0);
  });

  test('saveLocal runs before the flag is set and before signOut', () async {
    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.migrated);
    expect(callLog, ['saveLocal', 'signOut']);
    expect(flagAtSave, isNull);
    expect(legacy.flagAtSignOut, 'done');
  });

  test('migrated marks local dirty before the flag is set', () async {
    final recording = RecordingPrefs(prefs);

    final result = await runLegacyMigration(
      prefs: recording,
      legacy: legacy,
      cloud: cloud,
      local: local,
      clock: () => now,
      saveLocal: saveLocal,
    );

    expect(result.outcome, LegacyMigrationOutcome.migrated);
    expect(recording.flagWritten, isTrue);
    expect(recording.dirtyWhenFlagSet, isTrue);
  });

  test('usedICloud does not mark local dirty', () async {
    cloud.externalWrite(
      enc(
        AppState.empty().copyWith(
          modifiedAt: iCloudTime,
          legacyFirebaseUid: uid,
        ),
      ),
    );

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.usedICloud);
    expect(prefs.getBool('icloud_local_dirty'), isNull);
  });

  test('saveLocal throws → local not marked dirty', () async {
    saveLocalError = Exception('disk full');

    await run();

    expect(prefs.getBool('icloud_local_dirty'), isNull);
  });

  test('saveLocal runs before the flag on the usedICloud path', () async {
    cloud.externalWrite(
      enc(
        AppState.empty().copyWith(
          modifiedAt: iCloudTime,
          legacyFirebaseUid: uid,
        ),
      ),
    );

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.usedICloud);
    expect(callLog, ['saveLocal', 'signOut']);
    expect(flagAtSave, isNull);
  });

  test('saveLocal throws → failed, flag not set, not signed out', () async {
    saveLocalError = Exception('disk full');

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.failed);
    expect(identical(result.state, local), isTrue);
    expect(prefs.getString(flagKey), isNull);
    expect(legacy.signOutCount, 0);
    expect(callLog, ['saveLocal']);
  });

  test('saveLocal throws, then next run retries and migrates', () async {
    saveLocalError = Exception('disk full');
    await run();

    saveLocalError = null;
    expectMigrated(await run());
  });

  for (final hang in ['accountStatus', 'fetch']) {
    test('iCloud $hang never completes → migrated after 10 s timeout', () {
      fakeAsync((async) {
        if (hang == 'accountStatus') {
          cloud.accountStatusHangs = true;
        } else {
          cloud.fetchHangs = true;
        }
        ({LegacyMigrationOutcome outcome, AppState state})? result;
        run().then((value) => result = value);

        async.elapse(const Duration(milliseconds: 9900));
        expect(result, isNull);
        expect(saved, isEmpty);

        async.elapse(const Duration(milliseconds: 200));
        expect(result, isNotNull);
        expectMigrated(result!);
      });
    });
  }

  test('second run after success → notNeeded', () async {
    await run();
    legacy.signOutCount = 0;
    legacy.fetchCount = 0;

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.notNeeded);
    expect(legacy.fetchCount, 0);
    expect(legacy.signOutCount, 0);
  });

  test('second run after failure retries', () async {
    legacy.fetchError = Exception('offline');
    expectFailed(await run());

    legacy.fetchError = null;
    expectMigrated(await run());
  });

  group('runLegacyMigrationSafely', () {
    Future<LegacyMigrationResult> runSafely() => runLegacyMigrationSafely(
      prefs: prefs,
      legacy: legacy,
      cloud: cloud,
      local: local,
      clock: () => now,
      saveLocal: (state) async => saved.add(state),
    );

    test('migrated marks local dirty', () async {
      final result = await runSafely();

      expect(result.outcome, LegacyMigrationOutcome.migrated);
      expect(prefs.getBool('icloud_local_dirty'), isTrue);
    });

    test('failed does not mark local dirty', () async {
      legacy.fetchError = Exception('offline');

      final result = await runSafely();

      expect(result.outcome, LegacyMigrationOutcome.failed);
      expect(prefs.getBool('icloud_local_dirty'), isNull);
    });
  });
}
