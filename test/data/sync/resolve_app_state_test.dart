import 'package:flutter_test/flutter_test.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/sync/resolve_app_state.dart';

AppState state(DateTime? at, {String? uid}) {
  return AppState.empty().copyWith(modifiedAt: at, legacyFirebaseUid: uid);
}

final t1 = DateTime.utc(2026, 1, 1);
final t2 = DateTime.utc(2026, 2, 1);

SyncDecision run({
  required AppState local,
  AppState? remote,
  String? remoteTag,
  String? lastSyncedTag,
  bool localDirty = false,
}) {
  return resolveAppState(
    local: local,
    remote: remote,
    remoteTag: remoteTag,
    lastSyncedTag: lastSyncedTag,
    localDirty: localDirty,
  );
}

void main() {
  group('no remote', () {
    test('local written pushes', () {
      expect(run(local: state(t1)), SyncDecision.pushLocal);
    });
    test('local never written is a noop', () {
      expect(run(local: AppState.empty()), SyncDecision.keepLocalNoop);
    });
  });

  group('remote unchanged', () {
    test('dirty pushes', () {
      expect(
        run(
          local: state(t2),
          remote: state(t1),
          remoteTag: 'a',
          lastSyncedTag: 'a',
          localDirty: true,
        ),
        SyncDecision.pushLocal,
      );
    });
    test('clean is a noop', () {
      expect(
        run(
          local: state(t2),
          remote: state(t1),
          remoteTag: 'a',
          lastSyncedTag: 'a',
        ),
        SyncDecision.keepLocalNoop,
      );
    });
  });

  test(
    'never synced with remote takes remote even if local newer and dirty',
    () {
      expect(
        run(
          local: state(t2),
          remote: state(t1),
          remoteTag: 'a',
          localDirty: true,
        ),
        SyncDecision.takeRemote,
      );
    },
  );

  test('remote changed, local clean but newer takes remote', () {
    expect(
      run(
        local: state(t2),
        remote: state(t1),
        remoteTag: 'b',
        lastSyncedTag: 'a',
      ),
      SyncDecision.takeRemote,
    );
  });

  group('remote changed, local dirty', () {
    SyncDecision both(AppState local, AppState remote) => run(
      local: local,
      remote: remote,
      remoteTag: 'b',
      lastSyncedTag: 'a',
      localDirty: true,
    );
    test('newer local pushes', () {
      expect(both(state(t2), state(t1)), SyncDecision.pushLocal);
    });
    test('newer remote takes remote', () {
      expect(both(state(t1), state(t2)), SyncDecision.takeRemote);
    });
    test('equal takes remote', () {
      expect(both(state(t1), state(t1)), SyncDecision.takeRemote);
    });
  });

  group('legacy-origin rule', () {
    SyncDecision legacy(AppState remote) => run(
      local: state(t1, uid: 'u1'),
      remote: remote,
      remoteTag: 'a',
    );
    test('remote without uid -> push', () {
      expect(legacy(state(t2)), SyncDecision.pushLocal);
    });
    test('remote with other uid -> push', () {
      expect(legacy(state(t2, uid: 'u2')), SyncDecision.pushLocal);
    });
    test('remote with same uid -> take remote', () {
      expect(legacy(state(t2, uid: 'u1')), SyncDecision.takeRemote);
    });
    test('does not apply once synced', () {
      expect(
        run(
          local: state(t1, uid: 'u1'),
          remote: state(t2),
          remoteTag: 'b',
          lastSyncedTag: 'a',
        ),
        SyncDecision.takeRemote,
      );
    });
  });

  group('never-written guards', () {
    test('local never written, remote exists -> take remote', () {
      expect(
        run(local: AppState.empty(), remote: state(t1), remoteTag: 'a'),
        SyncDecision.takeRemote,
      );
    });
    test('remote never written, local written -> push', () {
      expect(
        run(local: state(t1), remote: AppState.empty(), remoteTag: 'a'),
        SyncDecision.pushLocal,
      );
    });
    test('both never written -> noop', () {
      expect(
        run(local: AppState.empty(), remote: AppState.empty(), remoteTag: 'a'),
        SyncDecision.keepLocalNoop,
      );
    });
  });

  test('cleared dirty newer state beats older full remote', () {
    expect(
      run(
        local: state(t2),
        remote: state(t1).copyWith(userName: 'full'),
        remoteTag: 'b',
        lastSyncedTag: 'a',
        localDirty: true,
      ),
      SyncDecision.pushLocal,
    );
  });

  test(
    'never-written local, dirty, tag unchanged, written remote -> take remote',
    () {
      expect(
        run(
          local: AppState.empty(),
          remote: state(t1),
          remoteTag: 'a',
          lastSyncedTag: 'a',
          localDirty: true,
        ),
        SyncDecision.takeRemote,
      );
    },
  );

  test('null remoteTag is not tag-unchanged; clean local takes remote', () {
    expect(
      run(local: state(t2), remote: state(t1), lastSyncedTag: 'a'),
      SyncDecision.takeRemote,
    );
  });
}
