import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';

const legacyMigrationFlagKey = 'legacy_firestore_migration_v1';
const _legacyMigrationDone = 'done';

enum LegacyMigrationOutcome { notNeeded, migrated, usedICloud, failed }

/// One-time copy of the Firestore state into local storage.
///
/// Returns the state the caller must save locally. For [notNeeded] and
/// [failed] that is [local], unchanged. The flag is set only after a
/// successful Firestore read; a failure leaves the user signed in so the next
/// launch retries. This function never writes local AppState storage, iCloud
/// or Firestore.
Future<({LegacyMigrationOutcome outcome, AppState state})> runLegacyMigration({
  required SharedPreferences prefs,
  required LegacyCloudSource legacy,
  required CloudStore cloud,
  required AppState local,
  required DateTime Function() clock,
}) async {
  if (prefs.getString(legacyMigrationFlagKey) == _legacyMigrationDone) {
    return (outcome: LegacyMigrationOutcome.notNeeded, state: local);
  }

  final String uid;
  final AppState firestoreState;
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

  await prefs.setString(legacyMigrationFlagKey, _legacyMigrationDone);
  try {
    await legacy.signOut();
  } catch (e) {
    debugPrint('Legacy migration: Firebase sign-out failed: $e');
  }
  return (outcome: outcome, state: state);
}

/// The iCloud state if another device of the same Firebase user already
/// migrated it, otherwise null. Any iCloud error counts as no record.
Future<AppState?> _iCloudStateMigratedBy(CloudStore cloud, String uid) async {
  try {
    if (await cloud.accountStatus() != CloudAccountStatus.available) {
      return null;
    }
    final snapshot = await cloud.fetch();
    if (snapshot == null) return null;
    final remote = AppState.fromJson(
      jsonDecode(snapshot.json) as Map<String, dynamic>,
    );
    return remote.legacyFirebaseUid == uid ? remote : null;
  } catch (e) {
    debugPrint('Legacy migration: iCloud check failed, using Firestore: $e');
    return null;
  }
}
