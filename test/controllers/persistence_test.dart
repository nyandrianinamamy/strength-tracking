import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/data/seed/demo_seed_data.dart';

/// [SharedPreferences] whose writes report failure.
class _FailingPreferences implements SharedPreferences {
  @override
  Future<bool> setString(String key, String value) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('shared preferences repository throws when the write fails', () async {
    final repository = SharedPreferencesAppStateRepository(
      _FailingPreferences(),
    );

    await expectLater(
      repository.save(AppState.empty()),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'shared preferences repository persists and reloads app state',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = SharedPreferencesAppStateRepository(preferences);
      final state = DemoSeedData.initialState();

      await repository.save(state);
      final loaded = await repository.load();

      expect(loaded.exercises.length, state.exercises.length);
      expect(loaded.routines.length, state.routines.length);
      expect(loaded.routineGroups.length, state.routineGroups.length);
      expect(loaded.sessions.length, state.sessions.length);
      expect(loaded.completedSessions.length, state.completedSessions.length);
      expect(loaded.activeRoutineGroupId, state.activeRoutineGroupId);
    },
  );

  test(
    'shared preferences repository deletes persisted account data',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = SharedPreferencesAppStateRepository(preferences);

      await repository.save(DemoSeedData.initialState());
      await repository.deleteUserData();

      final loaded = await repository.load();
      expect(loaded.toJson(), AppState.empty().toJson());
    },
  );

  test('memory repository deletes account data', () async {
    final repository = MemoryAppStateRepository(
      initialState: DemoSeedData.initialState(),
    );

    await repository.deleteUserData();

    expect(repository.state.toJson(), AppState.empty().toJson());
  });
}
