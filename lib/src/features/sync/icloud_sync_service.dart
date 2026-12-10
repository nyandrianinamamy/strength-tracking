import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/sync/resolve_app_state.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';

sealed class SyncStatus {
  const SyncStatus();
}

class SyncIdle extends SyncStatus {
  const SyncIdle();
}

class SyncInProgress extends SyncStatus {
  const SyncInProgress();
}

class SyncUpToDate extends SyncStatus {
  const SyncUpToDate(this.at);

  final DateTime at;
}

class SyncICloudUnavailable extends SyncStatus {
  const SyncICloudUnavailable();
}

class SyncError extends SyncStatus {
  const SyncError(this.message);

  final String message;
}

enum _Op { pull, push }

class _Unavailable implements Exception {
  const _Unavailable();
}

/// Syncs the whole [AppState] with a [CloudStore] using the rule in
/// [resolveAppState]. Operations run one at a time; a request made while one
/// runs is queued and runs once afterwards.
class ICloudSyncService implements SyncHook {
  ICloudSyncService({
    required CloudStore store,
    required SharedPreferences prefs,
    required AppState Function() readLocal,
    required void Function(AppState) applyRemote,
    DateTime Function()? clock,
    Duration debounce = const Duration(seconds: 2),
  }) : _store = store,
       _prefs = prefs,
       _readLocal = readLocal,
       _applyRemote = applyRemote,
       _clock = clock ?? (() => DateTime.now().toUtc()),
       _debounce = debounce,
       _lastChangeTag = prefs.getString(lastSyncedTagKey);

  static const lastSyncedTagKey = 'icloud_last_synced_tag';
  static const localDirtyKey = 'icloud_local_dirty';
  static const maxSaveAttempts = 3;

  final CloudStore _store;
  final SharedPreferences _prefs;
  final AppState Function() _readLocal;
  final void Function(AppState) _applyRemote;
  final DateTime Function() _clock;
  final Duration _debounce;

  final ValueNotifier<SyncStatus> _status = ValueNotifier(const SyncIdle());

  /// Change tag of the last record fetched or saved. Seeded from prefs.
  String? _lastChangeTag;

  /// Bumped on every local edit, so a save only clears the dirty flag when
  /// no edit arrived while it was in flight.
  int _editGeneration = 0;

  Timer? _debounceTimer;
  bool _busy = false;
  bool _disposed = false;
  _Op? _queuedOp;
  Completer<void>? _queuedDone;

  ValueListenable<SyncStatus> get status => _status;

  Future<void> pull() => _schedule(_Op.pull);

  /// Pushes now. A pending debounced push is cancelled, since this covers it.
  Future<void> pushNow() {
    _debounceTimer?.cancel();
    return _schedule(_Op.push);
  }

  /// True while local has edits that have not reached iCloud.
  bool get isLocalDirty => _prefs.getBool(localDirtyKey) ?? false;

  @override
  void localStateChanged() {
    if (_disposed) return;
    _editGeneration++;
    unawaited(_prefs.setBool(localDirtyKey, true));
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      if (!_disposed) unawaited(pushNow());
    });
  }

  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _queuedOp = null;
    _queuedDone?.complete();
    _queuedDone = null;
    _status.dispose();
  }

  Future<void> _schedule(_Op op) {
    if (_disposed) return Future.value();
    if (_busy) {
      // A pull covers a push: it pushes whenever local is dirty and wins.
      _queuedOp = (_queuedOp == _Op.pull || op == _Op.pull)
          ? _Op.pull
          : _Op.push;
      return (_queuedDone ??= Completer<void>()).future;
    }
    final done = Completer<void>();
    unawaited(_loop(op, done));
    return done.future;
  }

  Future<void> _loop(_Op first, Completer<void> firstDone) async {
    _busy = true;
    _Op? op = first;
    Completer<void>? done = firstDone;
    while (op != null && !_disposed) {
      await _run(op);
      done?.complete();
      op = _queuedOp;
      done = _queuedDone;
      _queuedOp = null;
      _queuedDone = null;
    }
    if (done != null && !done.isCompleted) done.complete();
    _busy = false;
  }

  Future<void> _run(_Op op) async {
    final previous = _status.value;
    _setStatus(const SyncInProgress());
    try {
      if (await _store.accountStatus() != CloudAccountStatus.available) {
        throw const _Unavailable();
      }
      final synced = switch (op) {
        _Op.pull => await _pull().then((_) => true),
        _Op.push => await _push(),
      };
      // A skipped push did not sync anything: keep the earlier status.
      _setStatus(synced ? SyncUpToDate(_clock()) : previous);
    } on _Unavailable {
      _setStatus(const SyncICloudUnavailable());
    } catch (error) {
      _setStatus(SyncError(error.toString()));
    }
  }

  Future<void> _pull() async {
    final snapshot = await _store.fetch();
    final remote = snapshot == null ? null : _parse(snapshot.json);
    if (snapshot != null) _lastChangeTag = snapshot.changeTag;

    final local = _readLocal();
    final decision = resolveAppState(
      local: local,
      remote: remote,
      remoteTag: snapshot?.changeTag,
      lastSyncedTag: _prefs.getString(lastSyncedTagKey),
      localDirty: _prefs.getBool(localDirtyKey) ?? false,
    );
    switch (decision) {
      case SyncDecision.takeRemote:
        await _takeRemote(remote!, snapshot!.changeTag);
      case SyncDecision.pushLocal:
        if (remote != null && _sameContent(local, remote)) {
          await _markSynced(snapshot!.changeTag, _editGeneration);
        } else {
          await _push();
        }
      case SyncDecision.keepLocalNoop:
        if (snapshot != null) {
          await _prefs.setString(lastSyncedTagKey, snapshot.changeTag);
        }
    }
  }

  /// Returns false when nothing was pushed because local was never written.
  Future<bool> _push() async {
    var local = _readLocal();
    if (local.isNeverWritten) return false;
    var changeTag = _lastChangeTag;
    for (var attempt = 1; ; attempt++) {
      final generation = _editGeneration;
      try {
        final newTag = await _store.save(
          jsonEncode(local.toJson()),
          changeTag: changeTag,
        );
        _lastChangeTag = newTag;
        await _markSynced(newTag, generation);
        return true;
      } on CloudConflict catch (conflict) {
        if (attempt >= maxSaveAttempts) {
          throw StateError('iCloud save kept conflicting after $attempt tries');
        }
        final server = conflict.server;
        final remote = _parse(server.json);
        _lastChangeTag = server.changeTag;
        local = _readLocal();
        final decision = resolveAppState(
          local: local,
          remote: remote,
          remoteTag: server.changeTag,
          lastSyncedTag: _prefs.getString(lastSyncedTagKey),
          localDirty: _prefs.getBool(localDirtyKey) ?? false,
        );
        switch (decision) {
          case SyncDecision.pushLocal:
            changeTag = server.changeTag;
          case SyncDecision.takeRemote:
            await _takeRemote(remote, server.changeTag);
            return true;
          case SyncDecision.keepLocalNoop:
            await _prefs.setString(lastSyncedTagKey, server.changeTag);
            return true;
        }
      }
    }
  }

  Future<void> _takeRemote(AppState remote, String tag) async {
    _applyRemote(remote);
    await _markSynced(tag, _editGeneration);
  }

  Future<void> _markSynced(String tag, int generation) async {
    await _prefs.setString(lastSyncedTagKey, tag);
    if (generation == _editGeneration) {
      await _prefs.setBool(localDirtyKey, false);
    }
  }

  AppState _parse(String json) {
    try {
      return AppState.fromJson(jsonDecode(json) as Map<String, dynamic>);
    } catch (error) {
      throw FormatException('Unreadable iCloud data: $error');
    }
  }

  bool _sameContent(AppState a, AppState b) =>
      jsonEncode(a.toJson()) == jsonEncode(b.toJson());

  void _setStatus(SyncStatus status) {
    if (!_disposed) _status.value = status;
  }
}
