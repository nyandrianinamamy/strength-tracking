import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/seed/demo_seed_data.dart';

abstract class AppStateRepository {
  Future<AppState> load();
  Future<void> save(AppState state);
  Future<void> deleteUserData();
}

class SharedPreferencesAppStateRepository implements AppStateRepository {
  SharedPreferencesAppStateRepository(this._preferences);

  static const _storageKey = 'strength_training_tracker_state_v1';
  final SharedPreferences _preferences;

  @override
  Future<AppState> load() async {
    final raw = _preferences.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      return AppState.empty();
    }

    return AppState.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  /// Throws when the platform reports the write did not persist.
  @override
  Future<void> save(AppState state) async {
    final saved = await _preferences.setString(
      _storageKey,
      jsonEncode(state.toJson()),
    );
    if (!saved) {
      throw StateError('Local state was not saved');
    }
  }

  @override
  Future<void> deleteUserData() async {
    await _preferences.remove(_storageKey);
  }
}

class MemoryAppStateRepository implements AppStateRepository {
  MemoryAppStateRepository({AppState? initialState})
    : _state = initialState ?? DemoSeedData.initialState();

  AppState _state;

  @override
  Future<AppState> load() async => _state;

  @override
  Future<void> save(AppState state) async {
    _state = state;
  }

  @override
  Future<void> deleteUserData() async {
    _state = AppState.empty();
  }

  AppState get state => _state;
}
