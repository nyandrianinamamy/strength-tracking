import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';

const fakeLegacyUid = 'firebase-uid-1';

class FakeLegacyCloudSource implements LegacyCloudSource {
  FakeLegacyCloudSource({
    this.signedIn = true,
    AppState? state,
    this.uidValue = fakeLegacyUid,
  }) : state = state ?? AppState.empty().copyWith(userName: 'Firestore user');

  bool signedIn;

  /// Null means no Firestore document.
  AppState? state;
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
  List<String>? callLog;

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
  Future<AppState?> fetchState() async {
    fetchCount++;
    final error = fetchError;
    if (error != null) throw error;
    return state;
  }

  @override
  Future<void> signOut() async {
    signOutCount++;
    callLog?.add('signOut');
    flagAtSignOut = prefsToObserve?.getString(legacyMigrationFlagKey);
    final error = signOutError;
    if (error != null) throw error;
  }
}
