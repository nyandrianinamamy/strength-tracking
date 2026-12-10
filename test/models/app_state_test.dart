import 'package:flutter_test/flutter_test.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/models/routine_group.dart';

void main() {
  test('weekly training target defaults to three days and round-trips', () {
    final state = AppState(
      exercises: [],
      routines: [],
      sessions: [],
      weeklyTrainingTargetDays: 4,
    );

    final roundTrip = AppState.fromJson(state.toJson());

    expect(AppState.empty().weeklyTrainingTargetDays, 3);
    expect(roundTrip.weeklyTrainingTargetDays, 4);
    expect(
      state.copyWith(weeklyTrainingTargetDays: 2).weeklyTrainingTargetDays,
      2,
    );
  });

  test('app state json round-trip preserves routine groups', () {
    final state = AppState(
      exercises: [],
      routines: [],
      routineGroups: [
        RoutineGroup(
          id: 'group_1',
          name: 'PPL',
          routineIds: ['push', 'pull', 'legs'],
          pendingRoutineIds: ['legs', 'pull'],
        ),
      ],
      sessions: [],
      activeRoutineGroupId: 'group_1',
    );

    final roundTrip = AppState.fromJson(state.toJson());

    expect(roundTrip.activeRoutineGroupId, 'group_1');
    expect(roundTrip.routineGroups, hasLength(1));
    expect(roundTrip.routineGroups.first.pendingRoutineIds, ['legs', 'pull']);
  });

  test('modifiedAt round-trips through JSON', () {
    final time = DateTime.utc(2026, 12, 10, 8, 30);
    final state = AppState.empty().copyWith(modifiedAt: time);

    final json = state.toJson();
    final roundTrip = AppState.fromJson(json);

    expect(json['modifiedAt'], time.toIso8601String());
    expect(roundTrip.modifiedAt, time);
    expect(roundTrip.modifiedAt.isUtc, isTrue);
    expect(roundTrip.isNeverWritten, isFalse);
  });

  test('old JSON without modifiedAt parses as epoch', () {
    final json = AppState.empty().toJson()..remove('modifiedAt');

    final state = AppState.fromJson(json);

    expect(state.modifiedAt, AppState.epoch);
    expect(state.isNeverWritten, isTrue);
  });

  test('empty state is never written', () {
    expect(AppState.empty().isNeverWritten, isTrue);
  });

  test('legacyFirebaseUid round-trips and survives copyWith', () {
    final state = AppState.empty().copyWith(legacyFirebaseUid: 'u1');

    expect(AppState.fromJson(state.toJson()).legacyFirebaseUid, 'u1');
    expect(state.copyWith(userName: 'x').legacyFirebaseUid, 'u1');
    expect(AppState.empty().legacyFirebaseUid, isNull);
  });

  test('local-zone epoch instant is never written', () {
    final state = AppState(
      exercises: const [],
      routines: const [],
      sessions: const [],
      modifiedAt: AppState.epoch.toLocal(),
    );

    expect(state.isNeverWritten, isTrue);
    expect(state.modifiedAt.isUtc, isTrue);
  });

  test('malformed modifiedAt falls back to epoch', () {
    final json = AppState.empty().toJson()..['modifiedAt'] = 'not-a-date';

    expect(AppState.fromJson(json).isNeverWritten, isTrue);
  });
}
