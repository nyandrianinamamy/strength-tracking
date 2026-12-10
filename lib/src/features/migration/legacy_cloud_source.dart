import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:strength_training_tracker/firebase_options.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';

/// Read-only access to the pre-iCloud Firestore data. Removed in release N+1.
abstract class LegacyCloudSource {
  /// Prepares the backend. Safe to call more than once.
  Future<void> initialize();

  Future<bool> hasSignedInUser();

  /// The signed-in user's id. Only valid when [hasSignedInUser] is true.
  Future<String> currentUid();

  /// Reads the signed-in user's state from the server, bypassing any cache.
  /// Returns [AppState.empty] when the user has no stored document.
  Future<AppState> fetchState();

  Future<void> signOut();
}

class FirebaseLegacyCloudSource implements LegacyCloudSource {
  static const _fetchTimeout = Duration(seconds: 20);

  @override
  Future<void> initialize() async {
    if (Firebase.apps.isNotEmpty) return;
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }

  @override
  Future<bool> hasSignedInUser() async =>
      FirebaseAuth.instance.currentUser != null;

  @override
  Future<String> currentUid() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw StateError('No signed-in Firebase user');
    }
    return user.uid;
  }

  @override
  Future<AppState> fetchState() async {
    final uid = await currentUid();
    final snapshot = await FirebaseFirestore.instance
        .collection('users')
        .doc(uid)
        .collection('data')
        .doc('state')
        .get(const GetOptions(source: Source.server))
        .timeout(_fetchTimeout);
    final data = snapshot.data();
    if (!snapshot.exists || data == null) {
      return AppState.empty();
    }
    return AppState.fromJson(data);
  }

  @override
  Future<void> signOut() => FirebaseAuth.instance.signOut();
}
