import 'package:strength_training_tracker/src/data/models/app_state.dart';

enum SyncDecision { keepLocalNoop, pushLocal, takeRemote }

SyncDecision resolveAppState({
  required AppState local,
  required AppState? remote,
  required String? remoteTag,
  required String? lastSyncedTag,
  required bool localDirty,
}) {
  if (remote == null) {
    return local.isNeverWritten
        ? SyncDecision.keepLocalNoop
        : SyncDecision.pushLocal;
  }

  final localLegacyUid = local.legacyFirebaseUid;
  if (lastSyncedTag == null && localLegacyUid != null) {
    return remote.legacyFirebaseUid == localLegacyUid
        ? SyncDecision.takeRemote
        : SyncDecision.pushLocal;
  }

  if (local.isNeverWritten) {
    return remote.isNeverWritten
        ? SyncDecision.keepLocalNoop
        : SyncDecision.takeRemote;
  }
  if (remote.isNeverWritten) {
    return SyncDecision.pushLocal;
  }

  if (remoteTag != null && remoteTag == lastSyncedTag) {
    return localDirty ? SyncDecision.pushLocal : SyncDecision.keepLocalNoop;
  }
  if (lastSyncedTag == null || !localDirty) {
    return SyncDecision.takeRemote;
  }
  return local.modifiedAt.isAfter(remote.modifiedAt)
      ? SyncDecision.pushLocal
      : SyncDecision.takeRemote;
}
