import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';

const legacyMigrationFlagKey = 'legacy_firestore_migration_v1';
const _legacyMigrationDone = 'done';

enum LegacyMigrationOutcome { notNeeded, migrated, usedICloud, failed }

typedef LegacyMigrationResult = ({
  LegacyMigrationOutcome outcome,
  AppState state,
});

const _iCloudCheckTimeout = Duration(seconds: 10);

/// One-time copy of the Firestore state into local storage.
///
/// On [migrated] or [usedICloud] the new state is passed to [saveLocal] and
/// returned. Only after [saveLocal] completes is the flag set and the user
/// signed out of Firebase, so a crash before then retries on the next launch.
/// For [notNeeded] and [failed] the returned state is [local], unchanged.
/// A failure leaves the flag unset and the user signed in. This function
/// never writes iCloud or Firestore.
Future<LegacyMigrationResult> runLegacyMigration({
  required SharedPreferences prefs,
  required LegacyCloudSource legacy,
  required CloudStore cloud,
  required AppState local,
  required DateTime Function() clock,
  required Future<void> Function(AppState state) saveLocal,
}) async {
  if (prefs.getString(legacyMigrationFlagKey) == _legacyMigrationDone) {
    return (outcome: LegacyMigrationOutcome.notNeeded, state: local);
  }

  final String uid;
  final AppState? firestoreState;
  try {
    await legacy.initialize();
    if (!await legacy.hasSignedInUser()) {
      // Not marked done: a background launch can see an empty keychain.
      return (outcome: LegacyMigrationOutcome.notNeeded, state: local);
    }
    uid = await legacy.currentUid();
    firestoreState = await legacy.fetchState();
  } catch (e) {
    debugPrint('Legacy migration: Firestore read failed, will retry: $e');
    return (outcome: LegacyMigrationOutcome.failed, state: local);
  }

  if (firestoreState == null) {
    // No Firestore document: nothing to migrate.
    await _finish(prefs, legacy);
    return (outcome: LegacyMigrationOutcome.notNeeded, state: local);
  }

  final iCloudState = await _iCloudStateMigratedBy(cloud, uid);
  final LegacyMigrationOutcome outcome;
  final AppState state;
  if (iCloudState != null) {
    outcome = LegacyMigrationOutcome.usedICloud;
    state = iCloudState;
  } else {
    outcome = LegacyMigrationOutcome.migrated;
    // A fresh modifiedAt plus the uid lets this state win the first sync.
    state = firestoreState.copyWith(
      legacyFirebaseUid: uid,
      modifiedAt: clock(),
    );
  }

  try {
    await saveLocal(state);
  } catch (e) {
    debugPrint('Legacy migration: local save failed, will retry: $e');
    return (outcome: LegacyMigrationOutcome.failed, state: local);
  }

  await _finish(prefs, legacy);
  return (outcome: outcome, state: state);
}

/// [runLegacyMigration] where any exception counts as
/// [LegacyMigrationOutcome.failed] with [local] unchanged. After
/// [LegacyMigrationOutcome.migrated] it marks local as dirty, so the migrated
/// state is pushed even when this device already has a synced tag.
Future<LegacyMigrationResult> runLegacyMigrationSafely({
  required SharedPreferences prefs,
  required LegacyCloudSource legacy,
  required CloudStore cloud,
  required AppState local,
  required DateTime Function() clock,
  required Future<void> Function(AppState state) saveLocal,
}) async {
  final LegacyMigrationResult result;
  try {
    result = await runLegacyMigration(
      prefs: prefs,
      legacy: legacy,
      cloud: cloud,
      local: local,
      clock: clock,
      saveLocal: saveLocal,
    );
  } catch (e) {
    debugPrint('Legacy migration failed, will retry: $e');
    return (outcome: LegacyMigrationOutcome.failed, state: local);
  }
  if (result.outcome == LegacyMigrationOutcome.migrated) {
    try {
      await prefs.setBool(ICloudSyncService.localDirtyKey, true);
    } catch (e) {
      debugPrint('Legacy migration: marking local dirty failed: $e');
    }
  }
  return result;
}

/// Marks the migration done, then signs out of Firebase. A sign-out error is
/// logged and ignored because the flag is already set.
Future<void> _finish(SharedPreferences prefs, LegacyCloudSource legacy) async {
  await prefs.setString(legacyMigrationFlagKey, _legacyMigrationDone);
  try {
    await legacy.signOut();
  } catch (e) {
    debugPrint('Legacy migration: Firebase sign-out failed: $e');
  }
}

/// The iCloud state if another device of the same Firebase user already
/// migrated it, otherwise null. Any iCloud error, or no answer within
/// [_iCloudCheckTimeout], counts as no record.
Future<AppState?> _iCloudStateMigratedBy(CloudStore cloud, String uid) async {
  try {
    return await _readICloudState(cloud, uid).timeout(_iCloudCheckTimeout);
  } catch (e) {
    debugPrint('Legacy migration: iCloud check failed, using Firestore: $e');
    return null;
  }
}

Future<AppState?> _readICloudState(CloudStore cloud, String uid) async {
  if (await cloud.accountStatus() != CloudAccountStatus.available) {
    return null;
  }
  final snapshot = await cloud.fetch();
  if (snapshot == null) return null;
  final remote = AppState.fromJson(
    jsonDecode(snapshot.json) as Map<String, dynamic>,
  );
  return remote.legacyFirebaseUid == uid ? remote : null;
}
