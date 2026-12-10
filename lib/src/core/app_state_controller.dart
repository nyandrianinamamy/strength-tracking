import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';

final initialAppStateProvider = Provider<AppState>(
  (ref) =>
      throw UnimplementedError('initialAppStateProvider must be overridden'),
);

final appStateRepositoryProvider = Provider<AppStateRepository>(
  (ref) =>
      throw UnimplementedError('appStateRepositoryProvider must be overridden'),
);

final appStateControllerProvider =
    NotifierProvider<AppStateController, AppState>(AppStateController.new);

class AppStateController extends Notifier<AppState> {
  @override
  AppState build() => ref.watch(initialAppStateProvider);

  void replaceState(AppState nextState) {
    final stamped = nextState.copyWith(modifiedAt: ref.read(clockProvider)());
    _applyAndSave(stamped);
    ref.read(syncHookProvider).localStateChanged();
  }

  /// Applies state received from sync. Keeps the incoming modifiedAt and does
  /// not notify the sync hook.
  void applySyncedState(AppState syncedState) {
    _applyAndSave(syncedState);
  }

  void _applyAndSave(AppState next) {
    state = next;
    unawaited(
      ref.read(appStateRepositoryProvider).save(next).catchError((e) {
        debugPrint('Failed to save state: $e');
      }),
    );
  }

  void updateState(AppState Function(AppState currentState) update) {
    replaceState(update(state));
  }
}
