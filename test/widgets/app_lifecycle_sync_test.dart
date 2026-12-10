import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/app/app.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/data/seed/demo_seed_data.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';
import 'package:strength_training_tracker/src/features/training_engine/training_engine_provider.dart';
import 'package:strength_training_tracker/src/features/training_engine/training_engine_state_repository.dart';

import '../features/sync/fake_cloud_store.dart';
import '../features/sync/sync_test_overrides.dart';

void main() {
  late FakeCloudStore store;
  late ProviderContainer container;

  Future<void> pumpApp(
    WidgetTester tester, {
    bool restoreRequired = false,
  }) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    store = FakeCloudStore();
    final repository = MemoryAppStateRepository(
      initialState: DemoSeedData.initialState(),
    );
    container = ProviderContainer(
      overrides: [
        appStateRepositoryProvider.overrideWithValue(repository),
        initialAppStateProvider.overrideWithValue(repository.state),
        trainingEngineStateRepositoryProvider.overrideWithValue(
          MemoryTrainingEngineStateRepository(),
        ),
        legacyRestoreRequiredProvider.overrideWith((ref) => restoreRequired),
        ...syncTestOverrides(prefs, store: store),
        syncHookProvider.overrideWith(
          (ref) => ref.watch(iCloudSyncServiceProvider),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const StrengthTrainingApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('pulls after the first frame and on resume', (tester) async {
    await pumpApp(tester);
    expect(store.fetchCount, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(store.fetchCount, 2);
  });

  testWidgets('does not pull while restore is required, pulls once cleared', (
    tester,
  ) async {
    await pumpApp(tester, restoreRequired: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(store.fetchCount, 0);

    container.read(legacyRestoreRequiredProvider.notifier).state = false;
    await tester.pumpAndSettle();

    expect(store.fetchCount, 1);
  });

  void background(WidgetTester tester) {
    // iOS sends these back to back when the app is backgrounded.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  }

  void edit() {
    container
        .read(appStateControllerProvider.notifier)
        .updateState((s) => s.copyWith(userName: 'Edited'));
  }

  testWidgets('backgrounding with unpushed edits pushes once, without waiting '
      'for the debounce', (tester) async {
    await pumpApp(tester);
    final savesBefore = store.saveCount;
    edit();

    background(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(store.saveCount, savesBefore + 1);

    // The cancelled debounce timer does not push again.
    await tester.pump(const Duration(seconds: 3));
    expect(store.saveCount, savesBefore + 1);
  });

  testWidgets('backgrounding with nothing to push does not save', (
    tester,
  ) async {
    await pumpApp(tester);
    final savesBefore = store.saveCount;

    background(tester);
    await tester.pump(const Duration(seconds: 3));

    expect(store.saveCount, savesBefore);
  });

  testWidgets('backgrounding while restore is required does not push', (
    tester,
  ) async {
    await pumpApp(tester, restoreRequired: true);
    edit();

    background(tester);
    await tester.pump(const Duration(milliseconds: 100));

    expect(store.saveCount, 0);
    // Let the debounce timer run out before the test ends.
    await tester.pump(const Duration(seconds: 3));
  });
}
