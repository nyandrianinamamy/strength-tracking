import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';

class _RecordingHook implements SyncHook {
  int calls = 0;

  @override
  void localStateChanged() => calls++;
}

void main() {
  final fixed = DateTime.utc(2026, 12, 10, 12);
  late MemoryAppStateRepository repo;
  late _RecordingHook hook;
  late ProviderContainer container;

  setUp(() {
    repo = MemoryAppStateRepository(initialState: AppState.empty());
    hook = _RecordingHook();
    container = ProviderContainer(
      overrides: [
        initialAppStateProvider.overrideWithValue(AppState.empty()),
        appStateRepositoryProvider.overrideWithValue(repo),
        syncHookProvider.overrideWithValue(hook),
        clockProvider.overrideWithValue(() => fixed),
      ],
    );
    addTearDown(container.dispose);
  });

  test(
    'replaceState stamps modifiedAt from clock and notifies sync hook once',
    () async {
      container
          .read(appStateControllerProvider.notifier)
          .replaceState(AppState.empty());
      await Future<void>.delayed(Duration.zero);

      expect(container.read(appStateControllerProvider).modifiedAt, fixed);
      expect(repo.state.modifiedAt, fixed);
      expect(hook.calls, 1);
    },
  );

  test('updateState stamps modifiedAt', () {
    container.read(appStateControllerProvider.notifier).updateState((s) => s);

    expect(container.read(appStateControllerProvider).modifiedAt, fixed);
  });

  test(
    'applySyncedState keeps the incoming modifiedAt, saves to repository, does not notify hook',
    () async {
      final incoming = AppState.empty().copyWith(
        modifiedAt: DateTime.utc(2026, 1, 2),
      );
      container
          .read(appStateControllerProvider.notifier)
          .applySyncedState(incoming);
      await Future<void>.delayed(Duration.zero);

      expect(
        container.read(appStateControllerProvider).modifiedAt,
        DateTime.utc(2026, 1, 2),
      );
      expect(repo.state.modifiedAt, DateTime.utc(2026, 1, 2));
      expect(hook.calls, 0);
    },
  );
}
