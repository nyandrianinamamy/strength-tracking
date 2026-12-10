import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';

import 'fake_cloud_store.dart';

const tagKey = 'icloud_last_synced_tag';
const dirtyKey = 'icloud_local_dirty';

final t1 = DateTime.utc(2026, 1, 1);
final t2 = DateTime.utc(2026, 2, 1);
final t3 = DateTime.utc(2026, 3, 1);
final now = DateTime.utc(2026, 12, 10, 12);

AppState written(DateTime at, {String? uid}) =>
    AppState.empty().copyWith(modifiedAt: at, legacyFirebaseUid: uid);

String enc(AppState state) => jsonEncode(state.toJson());

void main() {
  late FakeCloudStore store;
  late SharedPreferences prefs;
  late AppState local;
  late List<AppState> applied;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    store = FakeCloudStore();
    local = AppState.empty();
    applied = [];
  });

  ICloudSyncService build() {
    return ICloudSyncService(
      store: store,
      prefs: prefs,
      readLocal: () => local,
      applyRemote: (state) {
        applied.add(state);
        local = state;
      },
      clock: () => now,
    );
  }

  Matcher upToDate() => isA<SyncUpToDate>().having((s) => s.at, 'at', now);

  test('pull with no record and local written pushes local', () async {
    local = written(t1);
    final service = build();

    await service.pull();

    expect(store.record!.json, enc(local));
    expect(prefs.getString(tagKey), store.record!.changeTag);
    expect(prefs.getBool(dirtyKey), isFalse);
    expect(applied, isEmpty);
    expect(service.status.value, upToDate());
  });

  test('pull takes remote when remote changed and local clean', () async {
    store.externalWrite(enc(written(t2)));
    await prefs.setString(tagKey, 'tag-old');
    local = written(t1);
    final service = build();

    await service.pull();

    expect(applied.single.modifiedAt, t2);
    expect(service.status.value, upToDate());
    expect(prefs.getString(tagKey), store.record!.changeTag);
    expect(prefs.getBool(dirtyKey), isFalse);
    expect(store.saveCount, 0);
  });

  test('stale clean device with newer modifiedAt still takes remote', () async {
    store.externalWrite(enc(written(t1)));
    await prefs.setString(tagKey, 'tag-old');
    local = written(t2);
    final service = build();

    await service.pull();

    expect(applied.single.modifiedAt, t1);
    expect(store.saveCount, 0);
    expect(prefs.getString(tagKey), store.record!.changeTag);
  });

  test('dirty flag survives restart and next pull pushes', () {
    store.externalWrite(enc(written(t1)));
    final syncedTag = store.record!.changeTag;
    local = written(t1);

    fakeAsync((async) {
      prefs.setString(tagKey, syncedTag);
      final first = build();
      local = written(t2);
      first.localStateChanged();
      async.flushMicrotasks();
      first.dispose();
      async.elapse(const Duration(seconds: 5));

      expect(store.saveCount, 0);
      expect(prefs.getBool(dirtyKey), isTrue);

      final second = build();
      second.pull();
      async.flushMicrotasks();

      expect(store.record!.json, enc(local));
      expect(store.saveTags, [syncedTag]);
      expect(prefs.getBool(dirtyKey), isFalse);
      expect(prefs.getString(tagKey), store.record!.changeTag);
      expect(applied, isEmpty);
      second.dispose();
    });
  });

  test('never-synced device takes remote even if dirty and newer', () async {
    store.externalWrite(enc(written(t1)));
    await prefs.setBool(dirtyKey, true);
    local = written(t2);
    final service = build();

    await service.pull();

    expect(applied.single.modifiedAt, t1);
    expect(store.saveCount, 0);
    expect(prefs.getString(tagKey), store.record!.changeTag);
    expect(prefs.getBool(dirtyKey), isFalse);
  });

  test('legacy-migrated local beats unrelated remote on first pull', () async {
    store.externalWrite(enc(written(t2, uid: 'other-uid')));
    final remoteTag = store.record!.changeTag;
    local = written(t1, uid: 'firebase-uid');
    final service = build();

    await service.pull();

    expect(applied, isEmpty);
    expect(store.record!.json, enc(local));
    expect(store.saveTags, [remoteTag]);
    expect(prefs.getString(tagKey), store.record!.changeTag);
    expect(service.status.value, upToDate());
  });

  test('localStateChanged debounces multiple edits into one save', () {
    fakeAsync((async) {
      final service = build();
      local = written(t1);
      service.localStateChanged();
      async.elapse(const Duration(seconds: 1));
      local = written(t2);
      service.localStateChanged();
      async.elapse(const Duration(milliseconds: 500));
      local = written(t3);
      service.localStateChanged();
      async.elapse(const Duration(milliseconds: 1900));

      expect(store.saveCount, 0);
      expect(prefs.getBool(dirtyKey), isTrue);

      async.elapse(const Duration(milliseconds: 200));

      expect(store.saveCount, 1);
      expect(store.record!.json, enc(written(t3)));
      expect(prefs.getBool(dirtyKey), isFalse);
      service.dispose();
    });
  });

  group('push conflicts', () {
    late String syncedTag;

    setUp(() async {
      store.externalWrite(enc(written(t1)));
      syncedTag = store.record!.changeTag;
      await prefs.setString(tagKey, syncedTag);
      await prefs.setBool(dirtyKey, true);
    });

    test(
      'conflict where local is newer retries with server tag and succeeds',
      () async {
        store.externalWrite(enc(written(t2)));
        final serverTag = store.record!.changeTag;
        local = written(t3);
        final service = build();

        await service.pushNow();

        expect(store.saveTags, [syncedTag, serverTag]);
        expect(store.record!.json, enc(local));
        expect(prefs.getString(tagKey), store.record!.changeTag);
        expect(prefs.getBool(dirtyKey), isFalse);
        expect(applied, isEmpty);
        expect(service.status.value, upToDate());
      },
    );

    test(
      'conflict where server is newer applies server state and stops',
      () async {
        store.externalWrite(enc(written(t3)));
        final serverTag = store.record!.changeTag;
        local = written(t2);
        final service = build();

        await service.pushNow();

        expect(store.saveCount, 1);
        expect(applied.single.modifiedAt, t3);
        expect(store.record!.json, enc(written(t3)));
        expect(prefs.getString(tagKey), serverTag);
        expect(prefs.getBool(dirtyKey), isFalse);
        expect(service.status.value, upToDate());
      },
    );

    test('gives up after 3 conflicts and sets SyncError', () async {
      final conflict = CloudConflict(
        CloudSnapshot(json: enc(written(t2)), changeTag: 'srv'),
      );
      for (var i = 0; i < 4; i++) {
        store.failNextSaveWith(conflict);
      }
      local = written(t3);
      final service = build();

      await service.pushNow();

      expect(store.saveCount, 3);
      expect(service.status.value, isA<SyncError>());
      expect(store.record!.json, enc(written(t1)));
      expect(prefs.getBool(dirtyKey), isTrue);
      expect(prefs.getString(tagKey), syncedTag);
      expect(applied, isEmpty);
    });

    test('clean stale device hitting a conflict takes remote', () async {
      await prefs.setBool(dirtyKey, false);
      store.externalWrite(enc(written(t2)));
      final serverTag = store.record!.changeTag;
      local = written(t3);
      final service = build();

      await service.pushNow();

      expect(store.saveTags, [syncedTag]);
      expect(store.record!.json, enc(written(t2)));
      expect(store.record!.changeTag, serverTag);
      expect(applied.single.modifiedAt, t2);
      expect(prefs.getString(tagKey), serverTag);
      expect(prefs.getBool(dirtyKey), isFalse);
      expect(service.status.value, upToDate());
    });
  });

  test('edit during an in-flight save runs a second save afterwards', () {
    fakeAsync((async) {
      final gate = Completer<void>();
      store.saveGate = gate;
      final service = build();
      local = written(t1);
      service.localStateChanged();
      async.elapse(const Duration(seconds: 2));
      expect(store.saveCount, 1);

      local = written(t2);
      service.localStateChanged();
      async.elapse(const Duration(seconds: 2));
      expect(store.saveCount, 1);

      store.saveGate = null;
      gate.complete();
      async.flushMicrotasks();

      expect(store.saveCount, 2);
      expect(store.record!.json, enc(written(t2)));
      expect(prefs.getBool(dirtyKey), isFalse);
      expect(prefs.getString(tagKey), store.record!.changeTag);
      expect(service.status.value, upToDate());
      service.dispose();
    });
  });

  test('push of a never-written local skips and keeps status idle', () async {
    final service = build();

    await service.pushNow();

    expect(store.saveCount, 0);
    expect(service.status.value, isA<SyncIdle>());
  });

  for (final bad in ['not json {', '{"exercises": 5}']) {
    test('unparseable remote JSON sets SyncError and does not call applyRemote'
        ' ($bad)', () async {
      store.externalWrite(enc(written(t1)));
      await prefs.setString(tagKey, store.record!.changeTag);
      store.externalWrite(bad);
      local = written(t2);
      await prefs.setBool(dirtyKey, true);
      final service = build();

      await service.pull();

      expect(service.status.value, isA<SyncError>());
      expect(applied, isEmpty);
      expect(store.saveCount, 0);
      expect(prefs.getString(tagKey), isNot(store.record!.changeTag));

      // A later push must not overwrite the record it could not read.
      await service.pushNow();

      expect(store.record!.json, bad);
      expect(service.status.value, isA<SyncError>());
      expect(applied, isEmpty);
    });
  }

  test('save failure sets SyncError and keeps local', () async {
    store.failNextSaveWith(Exception('network down'));
    local = written(t1);
    await prefs.setBool(dirtyKey, true);
    final service = build();

    await service.pushNow();

    expect(service.status.value, isA<SyncError>());
    expect(local.modifiedAt, t1);
    expect(applied, isEmpty);
    expect(store.record, isNull);
    expect(prefs.getBool(dirtyKey), isTrue);
  });

  test(
    'noAccount sets SyncICloudUnavailable and never calls fetch/save',
    () async {
      store.accountStatusResult = CloudAccountStatus.noAccount;
      local = written(t1);
      final service = build();

      await service.pull();
      expect(service.status.value, isA<SyncICloudUnavailable>());

      await service.pushNow();
      expect(service.status.value, isA<SyncICloudUnavailable>());

      expect(store.fetchCount, 0);
      expect(store.saveCount, 0);
    },
  );
}
