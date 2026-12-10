import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';

import '../sync/fake_cloud_store.dart';

const flagKey = 'legacy_firestore_migration_v1';
const uid = 'firebase-uid-1';
final now = DateTime.utc(2026, 12, 10, 12);
final iCloudTime = DateTime.utc(2026, 11, 1);

class FakeLegacyCloudSource implements LegacyCloudSource {
  FakeLegacyCloudSource({
    this.signedIn = true,
    AppState? state,
    this.uidValue = uid,
  }) : state = state ?? AppState.empty().copyWith(userName: 'Firestore user');

  bool signedIn;
  AppState state;
  String uidValue;
  Object? initializeError;
  Object? fetchError;
  Object? signOutError;
  SharedPreferences? prefsToObserve;

  int initializeCount = 0;
  int hasSignedInUserCount = 0;
  int fetchCount = 0;
  int signOutCount = 0;
  String? flagAtSignOut;

  @override
  Future<void> initialize() async {
    initializeCount++;
    final error = initializeError;
    if (error != null) throw error;
  }

  @override
  Future<bool> hasSignedInUser() async {
    hasSignedInUserCount++;
    return signedIn;
  }

  @override
  Future<String> currentUid() async => uidValue;

  @override
  Future<AppState> fetchState() async {
    fetchCount++;
    final error = fetchError;
    if (error != null) throw error;
    return state;
  }

  @override
  Future<void> signOut() async {
    signOutCount++;
    flagAtSignOut = prefsToObserve?.getString(flagKey);
    final error = signOutError;
    if (error != null) throw error;
  }
}

/// [FakeCloudStore] whose reads can throw.
class ThrowingCloudStore extends FakeCloudStore {
  Object? accountStatusError;
  Object? fetchError;

  @override
  Future<CloudAccountStatus> accountStatus() async {
    final error = accountStatusError;
    if (error != null) throw error;
    return super.accountStatus();
  }

  @override
  Future<CloudSnapshot?> fetch() async {
    final error = fetchError;
    if (error != null) {
      fetchCount++;
      throw error;
    }
    return super.fetch();
  }
}

String enc(AppState state) => jsonEncode(state.toJson());

void main() {
  late SharedPreferences prefs;
  late FakeLegacyCloudSource legacy;
  late ThrowingCloudStore cloud;
  late AppState local;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    legacy = FakeLegacyCloudSource()..prefsToObserve = prefs;
    cloud = ThrowingCloudStore();
    local = AppState.empty().copyWith(userName: 'Local user');
  });

  Future<({LegacyMigrationOutcome outcome, AppState state})> run() =>
      runLegacyMigration(
        prefs: prefs,
        legacy: legacy,
        cloud: cloud,
        local: local,
        clock: () => now,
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
  }

  void expectFailed(({LegacyMigrationOutcome outcome, AppState state}) result) {
    expect(result.outcome, LegacyMigrationOutcome.failed);
    expect(identical(result.state, local), isTrue);
    expect(prefs.getString(flagKey), isNull);
    expect(legacy.signOutCount, 0);
    expect(cloud.saveCount, 0);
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
  });

  test('initialize throws → failed, flag not set, not signed out', () async {
    legacy.initializeError = Exception('firebase init failed');

    final result = await run();

    expectFailed(result);
    expect(legacy.fetchCount, 0);
  });

  test('signed in, fetch throws → failed, flag not set, not signed out',
      () async {
    legacy.fetchError = Exception('offline');

    final result = await run();

    expectFailed(result);
    expect(cloud.fetchCount, 0);
  });

  test('signed in, fetch throws a non-Exception error → failed', () async {
    legacy.fetchError = TypeError();

    final result = await run();

    expectFailed(result);
  });

  test(
      'signed in, no iCloud record → migrated, state = legacy with '
      'legacyFirebaseUid = uid and modifiedAt = clock(), flag set, '
      'signed out', () async {
    final result = await run();

    expectMigrated(result);
    expect(cloud.fetchCount, 1);
  });

  test('migrated state is not isNeverWritten when Firestore JSON has no '
      'modifiedAt', () async {
    final firestoreJson = AppState.empty()
        .copyWith(userName: 'Firestore user')
        .toJson()
      ..remove('modifiedAt')
      ..remove('legacyFirebaseUid');
    legacy.state = AppState.fromJson(firestoreJson);
    expect(legacy.state.isNeverWritten, isTrue);

    final result = await run();

    expectMigrated(result);
    expect(result.state.isNeverWritten, isFalse);
  });

  test(
      'signed in, iCloud record with same legacyFirebaseUid → usedICloud, '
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
  });

  test('signed in, unrelated iCloud record → migrated with Firestore data',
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
  });

  test('signed in, iCloud record without legacyFirebaseUid → migrated',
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
  });

  test('signed in, iCloud unavailable → treated as no record (migrated)',
      () async {
    cloud.accountStatusResult = CloudAccountStatus.noAccount;
    cloud.externalWrite(
      enc(AppState.empty().copyWith(legacyFirebaseUid: uid)),
    );

    final result = await run();

    expectMigrated(result);
    expect(cloud.fetchCount, 0);
  });

  test('signed in, unparseable iCloud record → migrated', () async {
    cloud.externalWrite('not json {');

    expectMigrated(await run());
  });

  test('signed in, iCloud record of the wrong JSON shape → migrated',
      () async {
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

  test('missing Firestore doc (empty state) still migrates, stamped', () async {
    // Documents current behavior: a signed-in user with no Firestore doc
    // gets an empty state that carries the uid and a fresh modifiedAt.
    legacy.state = AppState.empty();

    final result = await run();

    expect(result.outcome, LegacyMigrationOutcome.migrated);
    expect(result.state.userName, '');
    expect(result.state.legacyFirebaseUid, uid);
    expect(result.state.modifiedAt, now);
    expect(prefs.getString(flagKey), 'done');
  });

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
}
