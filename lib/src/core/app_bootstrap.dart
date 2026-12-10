import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_cloud_source.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/cloudkit_store.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';
import 'package:strength_training_tracker/src/features/training_engine/training_engine_provider.dart';
import 'package:strength_training_tracker/src/features/training_engine/training_engine_state_repository.dart';

/// Where the sync service reads and writes the app state. Bootstrap points it
/// at a local variable; [buildContainer] points it at the controller.
class SyncStateBinding {
  SyncStateBinding({required this.readLocal, required this.applyRemote});

  AppState Function() readLocal;
  void Function(AppState) applyRemote;
}

class AppBootstrapResult {
  const AppBootstrapResult({
    required this.repository,
    required this.trainingEngineStateRepository,
    required this.initialState,
    required this.cloudStore,
    required this.legacyRestoreRequired,
    required this.prefs,
    required this.legacySource,
    required this.syncService,
    required this.syncBinding,
  });
  final AppStateRepository repository;
  final TrainingEngineStateRepository trainingEngineStateRepository;
  final AppState initialState;
  final CloudStore cloudStore;

  /// The legacy migration failed and there is no local data: show the
  /// restore screen instead of onboarding.
  final bool legacyRestoreRequired;
  final SharedPreferences prefs;
  final LegacyCloudSource legacySource;
  final ICloudSyncService syncService;
  final SyncStateBinding syncBinding;
}

/// Loads local state, runs the legacy migration, and on a fresh install waits
/// up to [initialFetchTimeout] for the iCloud record. Never blocks on the
/// network when local data exists.
Future<AppBootstrapResult> initializeApp({
  SharedPreferences? prefs,
  CloudStore? cloudStore,
  LegacyCloudSource? legacy,
  DateTime Function()? clock,
  Duration initialFetchTimeout = const Duration(seconds: 10),
}) async {
  final preferences = prefs ?? await SharedPreferences.getInstance();
  final cloud = cloudStore ?? const CloudKitStore();
  final legacySource = legacy ?? FirebaseLegacyCloudSource();
  final now = clock ?? () => DateTime.now().toUtc();
  final repository = SharedPreferencesAppStateRepository(preferences);
  final trainingEngineStateRepository =
      SharedPreferencesTrainingEngineStateRepository(preferences);

  var state = await repository.load();

  final migration = await runLegacyMigrationSafely(
    prefs: preferences,
    legacy: legacySource,
    cloud: cloud,
    local: state,
    clock: now,
    saveLocal: repository.save,
  );
  state = migration.state;
  // Wait for iCloud only when the migration produced nothing and did not
  // fail. After a failure, taking an unrelated record would set the synced
  // tag and turn off the legacy-origin rule for the later retry.
  final waitForICloud = migration.outcome == LegacyMigrationOutcome.notNeeded;

  final pendingSaves = <Future<void>>[];
  final binding = SyncStateBinding(
    readLocal: () => state,
    applyRemote: (remote) {
      state = remote;
      pendingSaves.add(
        repository.save(remote).catchError((Object e) {
          debugPrint('Bootstrap: saving iCloud state failed: $e');
        }),
      );
    },
  );
  final syncService = ICloudSyncService(
    store: cloud,
    prefs: preferences,
    readLocal: () => binding.readLocal(),
    applyRemote: (remote) => binding.applyRemote(remote),
    clock: now,
  );

  if (state.isNeverWritten && waitForICloud) {
    // Fresh install: wait for iCloud so a second device does not onboard
    // over real data. pull() returns at once when iCloud is unavailable.
    try {
      await syncService.pull().timeout(initialFetchTimeout);
    } catch (e) {
      debugPrint('Bootstrap: first iCloud fetch did not finish: $e');
    }
    await Future.wait(pendingSaves);
  }

  final legacyRestoreRequired =
      migration.outcome == LegacyMigrationOutcome.failed &&
      state.isNeverWritten;

  final migrated = migrateMuscleNames(state);
  if (migrated.exercises != state.exercises) {
    state = migrated;
    try {
      await repository.save(state);
    } catch (e) {
      debugPrint('Bootstrap: saving migrated muscle names failed: $e');
    }
  }

  return AppBootstrapResult(
    repository: repository,
    trainingEngineStateRepository: trainingEngineStateRepository,
    initialState: state,
    cloudStore: cloud,
    legacyRestoreRequired: legacyRestoreRequired,
    prefs: preferences,
    legacySource: legacySource,
    syncService: syncService,
    syncBinding: binding,
  );
}

ProviderContainer buildContainer(AppBootstrapResult result) {
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(result.prefs),
      appStateRepositoryProvider.overrideWithValue(result.repository),
      initialAppStateProvider.overrideWithValue(result.initialState),
      trainingEngineStateRepositoryProvider.overrideWithValue(
        result.trainingEngineStateRepository,
      ),
      cloudStoreProvider.overrideWithValue(result.cloudStore),
      legacySourceProvider.overrideWithValue(result.legacySource),
      legacyRestoreRequiredProvider.overrideWith(
        (ref) => result.legacyRestoreRequired,
      ),
      iCloudSyncServiceProvider.overrideWith((ref) {
        final binding = result.syncBinding;
        binding.readLocal = () => ref.read(appStateControllerProvider);
        binding.applyRemote = ref
            .read(appStateControllerProvider.notifier)
            .applySyncedState;
        ref.onDispose(result.syncService.dispose);
        return result.syncService;
      }),
      syncHookProvider.overrideWith(
        (ref) => ref.watch(iCloudSyncServiceProvider),
      ),
    ],
  );
  // Point the sync service at the controller now, so a bootstrap fetch that
  // timed out but completes later lands in the controller.
  container.read(iCloudSyncServiceProvider);
  return container;
}

AppState migrateMuscleNames(AppState state) {
  const migration = <String, List<String>>{
    'Back': ['Upper Back', 'Trapezius'],
    'Legs': ['Quadriceps', 'Hamstrings', 'Glutes'],
    'Arms': ['Biceps', 'Triceps'],
    'Shoulders': ['Deltoids'],
    'Quads': ['Quadriceps'],
    'Core': ['Abs', 'Obliques'],
    'Lats': ['Trapezius'],
  };

  bool changed = false;
  final updatedExercises = state.exercises.map((exercise) {
    final newPrimary = expandMuscles(exercise.primaryMuscles, migration);
    final newSecondary = expandMuscles(exercise.secondaryMuscles, migration);
    if (newPrimary != null || newSecondary != null) {
      changed = true;
      return exercise.copyWith(
        primaryMuscles: newPrimary ?? exercise.primaryMuscles,
        secondaryMuscles: newSecondary ?? exercise.secondaryMuscles,
      );
    }
    return exercise;
  }).toList();

  if (changed) {
    return state.copyWith(exercises: updatedExercises);
  }
  return state;
}

/// Returns expanded muscle list if any compound names found, null if no changes.
List<String>? expandMuscles(
  List<String> muscles,
  Map<String, List<String>> migration,
) {
  final hasCompound = muscles.any((m) => migration.containsKey(m));
  if (!hasCompound) return null;

  final expanded = <String>{};
  for (final muscle in muscles) {
    if (migration.containsKey(muscle)) {
      expanded.addAll(migration[muscle]!);
    } else {
      expanded.add(muscle);
    }
  }
  return expanded.toList();
}
