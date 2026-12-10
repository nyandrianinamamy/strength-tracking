# Local-first Kotrana with iCloud Sync Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove accounts and the Flutter web app. Store `AppState` locally and sync it through the user's private CloudKit database. Migrate the two existing Firestore users once.

**Architecture:** SharedPreferences is the on-device source of truth. `ICloudSyncService` pulls on launch and resume, and pushes (debounced) after local changes, through a `CloudStore` interface. The production implementation is a MethodChannel to Swift `CloudKitStore`. Conflicts use whole-state last-writer-wins on `AppState.modifiedAt`. A one-release `LegacyCloudSource` (Firebase) pulls existing Firestore data on first launch, then signs out.

**Tech Stack:** Flutter/Dart, Riverpod 2, go_router, shared_preferences, CloudKit (Swift, iOS 15 async APIs), firebase_core/auth/cloud_firestore (migration only), file_picker (hidden import).

**Spec:** `docs/superpowers/specs/2026-12-10-local-icloud-sync-design.md`

## Global Constraints

- iOS only. No `kIsWeb` branches, no `dart.library.js_interop` conditional imports, no `package:web`.
- CloudKit container `iCloud.dev.mamy-r.kotrana`, private database, zone `KotranaZone`, record type `AppState`, record name `state`, fields `payload` (CKAsset, UTF-8 JSON) and `schemaVersion` (Int64, value `1`).
- MethodChannel name `dev.mamy_r.kotrana/cloudkit`.
- Local storage key stays `strength_training_tracker_state_v1`. Flags: `legacy_firestore_migration_v1` (value `done`), `icloud_last_synced_tag` (String) and `icloud_local_dirty` (bool).
- `modifiedAt`: UTC ISO 8601 in JSON. A missing value parses to `DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)` (exposed as `AppState.epoch`).
- Execute tasks in this order: 0, 1, 2, 3, 4, 5, 7, 8, 6, 9. Onboarding and Settings must stop reading `authServiceProvider` before bootstrap stops providing it.
- Add files to the Xcode project with the `xcodeproj` Ruby gem (`ios/Gemfile` bundle), not by hand-editing `project.pbxproj`.
- Push debounce of about 2 s. Up to 3 conflict retries. First-launch iCloud wait of 10 s.
- The Firestore document is never deleted or written by the new build.
- Every user-visible string goes through l10n with both `app_en.arb` and `app_fr.arb`.
- `pubspec.yaml` build-number bumps from the commit hook are expected; don't revert them.

## Review Focus

1. **Corrupt or unparseable remote JSON.** Local state is untouched, status becomes `error`, and the app doesn't crash. Test in Task 3.
2. **App killed before the debounced push fires.** On next launch the pull sees local newer than remote and pushes. Test in Task 3.
3. **iCloud save fails (quota full, network, account removed).** Local state is kept, status becomes `error` or `iCloudUnavailable`, and nothing retries in a loop. Test in Task 3.
4. **Second device offline on first launch, user onboards, later comes online.** The remote record wins because this device has never synced. A stale device that was not edited by the user takes remote even if something stamped it. Tests in Tasks 1 and 3.
6. **Unrelated iCloud record during migration** (for example a test account under the same Apple ID). Firestore data wins, including when iCloud was unreachable at migration and the record shows up on the first pull. Tests in Tasks 1 and 5.
5. **Signed-in legacy user, Firestore fetch fails, local empty.** The restore screen shows, never onboarding, and Retry reruns the migration. Test in Tasks 5 and 6.

---

### Task 0: Firestore export tool and backups of both users

**Files:**
- Create: `tool/firestore_value_decoder.dart`, `tool/export_user_state.dart`, `docs/icloud-migration-device-test.md`
- Test: `test/tool/firestore_value_decoder_test.dart`

**Interfaces:**
- Produces:
  - `Object? decodeFirestoreValue(Map<String, dynamic>)` and `Map<String, dynamic> decodeFirestoreFields(Map<String, dynamic> fields)`
  - `dart run tool/export_user_state.dart --uid <uid> [--out file.json]`. It reads `KOTRANA_FIREBASE_ACCESS_TOKEN` (same pattern as `tool/verify_release_access.dart`), GETs `https://firestore.googleapis.com/v1/projects/myappv4/databases/(default)/documents/users/<uid>/data/state`, and writes plain JSON. With `--all-allowed`, it lists `users` and exports each uid.

- [ ] **Step 1: Write the failing decoder test.** It covers `stringValue`, `integerValue` (string → int), `doubleValue`, `booleanValue`, `nullValue`, `timestampValue` (→ ISO string), `arrayValue` (including an empty `{}`), and nested `mapValue`. A decoded sample document parses with `AppState.fromJson`.
- [ ] **Step 2: Run** `flutter test test/tool`. Expected: FAIL.
- [ ] **Step 3: Implement** the decoder and the tool.
- [ ] **Step 4: Run** `flutter test test/tool`. Expected: PASS.
- [ ] **Step 5: Backups (needs the developer's `gcloud` login; ask before running).** Export both real users to `~/kotrana-backups/<date>/<uid>.json`, outside the repo and never committed. Check that each parses with `AppState.fromJson` and that the exercise/routine/session counts are non-zero.
- [ ] **Step 6: Write `docs/icloud-migration-device-test.md`.** Include the spec's device-test steps (backups first; use a test Apple ID, not the developer's), plus these manual steps:
  1. Create the iCloud container in the Developer portal and enable iCloud (CloudKit) on `dev.mamy-r.kotrana`.
  2. Regenerate the match profiles (`bundle exec fastlane match appstore --force` and development).
  3. After the first dev run, deploy the CloudKit schema to production.
  4. Update the App Store Connect privacy label.
  5. Ask both users to update every device.
  6. Release N+1 cleanup list, from the spec.
- [ ] **Step 7: Commit** `feat: add Firestore export tool and device test checklist`

### Task 1: `AppState.modifiedAt` and the conflict rule

**Files:**
- Modify: `lib/src/data/models/app_state.dart`
- Create: `lib/src/data/sync/resolve_app_state.dart`
- Test: `test/models/app_state_test.dart`, `test/data/sync/resolve_app_state_test.dart`

**Interfaces:**
- Produces:
  - `AppState.modifiedAt` (DateTime, UTC); `static final DateTime AppState.epoch`; `bool get AppState.isNeverWritten` (`modifiedAt == epoch`)
  - `AppState.legacyFirebaseUid` (String?)
  - `copyWith({DateTime? modifiedAt, String? legacyFirebaseUid})`
  - `enum SyncDecision { keepLocalNoop, pushLocal, takeRemote }`
  - `SyncDecision resolveAppState({required AppState local, required AppState? remote, required String? remoteTag, required String? lastSyncedTag, required bool localDirty})`

- [ ] **Step 1: Write the failing tests**
  - `app_state_test.dart`: `'modifiedAt round-trips through JSON'` (a UTC time survives `toJson`/`fromJson`, and `toJson()['modifiedAt']` is an ISO string); `'old JSON without modifiedAt parses as epoch'` (`isNeverWritten` is true); `AppState.empty().isNeverWritten` is true.
  - `resolve_app_state_test.dart`:
    - no remote, local written → `pushLocal`; no remote, local never written → `keepLocalNoop`
    - remote tag == last synced, dirty → `pushLocal`; clean → `keepLocalNoop`
    - never synced (`lastSyncedTag == null`), remote exists, local newer and dirty → `takeRemote`
    - remote changed, local clean but with a newer `modifiedAt` → `takeRemote`
    - remote changed, local dirty: newer local → `pushLocal`, newer remote → `takeRemote`, equal → `takeRemote`
    - local `legacyFirebaseUid: 'u1'`, never synced, remote without uid (or `'u2'`) → `pushLocal`; remote with `'u1'` → `takeRemote`
    - written local vs. never-written remote → `pushLocal`
    - a cleared state (dirty, newer) vs. an older full remote → `pushLocal`
    - `legacyFirebaseUid` round-trips through JSON
- [ ] **Step 2: Run** `flutter test test/models/app_state_test.dart test/data/sync/resolve_app_state_test.dart`. Expected: FAIL (missing members).
- [ ] **Step 3: Implement.** Add the field (constructor default `epoch`), JSON (`modifiedAt.toUtc().toIso8601String()` and `DateTime.parse(...).toUtc()`), `copyWith`, and `resolveAppState`. Rule order (matches the spec):
    1. no remote → push if written, else noop
    2. legacy-origin rule
    3. never-written guards
    4. tag unchanged → push if dirty, else noop
    5. never synced → take remote
    6. local clean → take remote
    7. both changed → newer `modifiedAt` wins, ties to remote `AppState.epoch` must be usable as a const default: use a `static final` and make the constructor param nullable (`DateTime? modifiedAt`), assigning `modifiedAt ?? epoch` in an initializer list, since `DateTime` can't be const.
- [ ] **Step 4: Run** the same tests, then `flutter test`. Expected: PASS (no other test depends on `AppState` const-ness; fix any that does).
- [ ] **Step 5: Commit** `feat: add AppState.modifiedAt and sync resolver`

### Task 2: Controller stamping and the sync hook

**Files:**
- Modify: `lib/src/core/app_state_controller.dart`
- Create: `lib/src/features/sync/sync_hook.dart`
- Test: `test/core/app_state_controller_test.dart` (new)

**Interfaces:**
- Consumes: `AppState.modifiedAt` (Task 1).
- Produces:
  - `abstract class SyncHook { void localStateChanged(); }`
  - `final syncHookProvider = Provider<SyncHook>((ref) => const NoopSyncHook());`
  - `final clockProvider = Provider<DateTime Function()>((ref) => () => DateTime.now().toUtc());`
  - `AppStateController.replaceState(AppState)` stamps `modifiedAt = clock()`, saves through `appStateRepositoryProvider`, then calls `syncHook.localStateChanged()`
  - `AppStateController.applySyncedState(AppState)` sets state and saves locally without stamping and without calling the hook
  - `clearLocal()` is deleted (only sign-out used it)

- [ ] **Step 1: Write the failing tests**, using a `ProviderContainer` with `MemoryAppStateRepository`, a fixed clock, and a recording `SyncHook`:
  - `'replaceState stamps modifiedAt from clock and notifies sync hook once'`
  - `'updateState stamps modifiedAt'`
  - `'applySyncedState keeps the incoming modifiedAt, saves to repository, does not notify hook'`
- [ ] **Step 2: Run** `flutter test test/core/app_state_controller_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement** as specified. Remove `clearLocal` and its callers (the sign-out path in `settings_screen.dart` is removed in Task 8; to keep this commit compiling, delete just that call site now).
- [ ] **Step 4: Run** `flutter test`. Expected: PASS. Existing controller tests need no new overrides because of the default no-op hook.
- [ ] **Step 5: Commit** `feat: stamp local edits and add sync hook`

### Task 3: `CloudStore` contract and `ICloudSyncService`

**Files:**
- Create: `lib/src/features/sync/cloud_store.dart`, `lib/src/features/sync/icloud_sync_service.dart`
- Test: `test/features/sync/icloud_sync_service_test.dart`, `test/features/sync/fake_cloud_store.dart`

**Interfaces:**
- Consumes: `resolveAppState`, `ResolvedSide` (Task 1); `SyncHook` (Task 2).
- Produces:
  - `enum CloudAccountStatus { available, noAccount, restricted, temporarilyUnavailable, couldNotDetermine }`
  - `class CloudSnapshot { final String json; final String changeTag; }`
  - `class CloudConflict implements Exception { final CloudSnapshot server; }`
  - `abstract class CloudStore { Future<CloudAccountStatus> accountStatus(); Future<CloudSnapshot?> fetch(); Future<String> save(String json, {String? changeTag}); }`. `save` returns the new change tag or throws `CloudConflict`.
  - `sealed class SyncStatus` with `SyncIdle`, `SyncInProgress`, `SyncUpToDate(DateTime at)`, `SyncICloudUnavailable`, `SyncError(String message)`
  - `class ICloudSyncService implements SyncHook`, constructed with `{required CloudStore store, required SharedPreferences prefs, required AppState Function() readLocal, required void Function(AppState) applyRemote, DateTime Function()? clock, Duration debounce = const Duration(seconds: 2)}`. Methods: `Future<void> pull()`, `Future<void> pushNow()`, `void localStateChanged()` (sets `icloud_local_dirty` true, then a debounced `pushNow`), `ValueListenable<SyncStatus> get status`, `void dispose()`.
  - Persists `icloud_last_synced_tag` after every successful fetch-and-apply or save. Clears `icloud_local_dirty` after a successful save, or after taking remote.

- [ ] **Step 1: Write `FakeCloudStore`**, an in-memory record with an incrementing change tag. It supports `accountStatusResult`, `failNextSaveWith(Object)`, and `externalWrite(String json)`; the last simulates another device and bumps the tag.
- [ ] **Step 2: Write the failing tests**, using `fakeAsync` for debounce:
  - `'pull with no record and local written pushes local'`
  - `'pull takes remote when remote changed and local clean'` (`applyRemote` is called, `status` is `SyncUpToDate`, and the tag is persisted)
  - `'stale clean device with newer modifiedAt still takes remote'` (Review Focus 4)
  - `'dirty flag survives restart and next pull pushes'` (Review Focus 2: new service instance on the same prefs; the remote ends with the local JSON)
  - `'never-synced device takes remote even if dirty and newer'` (Review Focus 4)
  - `'legacy-migrated local beats unrelated remote on first pull'` (Review Focus 6)
  - `'localStateChanged debounces multiple edits into one save'`
  - `'conflict where local is newer retries with server tag and succeeds'`
  - `'conflict where server is newer applies server state and stops'`
  - `'gives up after 3 conflicts and sets SyncError'`
  - `'unparseable remote JSON sets SyncError and does not call applyRemote'` (Review Focus 1)
  - `'save failure sets SyncError and keeps local'` (Review Focus 3)
  - `'noAccount sets SyncICloudUnavailable and never calls fetch/save'`
- [ ] **Step 3: Run** `flutter test test/features/sync/icloud_sync_service_test.dart`. Expected: FAIL.
- [ ] **Step 4: Implement `ICloudSyncService`.** Keep `_lastChangeTag` in memory, set by fetch and save. Serialize operations: one in-flight op at a time, and a request that arrives during an op reruns once after it. On a pull where remote wins, call `applyRemote`; where local wins and the JSON differs, `pushNow()`. When `jsonDecode` or `AppState.fromJson` throws, report `SyncError`.
- [ ] **Step 5: Run** the tests. Expected: PASS.
- [ ] **Step 6: Commit** `feat: add iCloud sync service with last-writer-wins`

### Task 4: Native CloudKit store and iOS capabilities

**Files:**
- Create: `ios/Runner/CloudKitStore.swift`, `lib/src/features/sync/cloudkit_store.dart`
- Modify: `ios/Runner/AppDelegate.swift`, `ios/Runner/Runner.entitlements`, `ios/Runner/Info.plist`, `ios/Runner.xcodeproj/project.pbxproj` (add the Swift file to the Runner target with a one-off `xcodeproj` gem script run via `bundle exec ruby`, not a hand edit), `test/core/release_ios_metadata_test.dart`
- Test: `test/features/sync/cloudkit_store_test.dart`

**Interfaces:**
- Consumes: the `CloudStore` contract (Task 3).
- Produces: `class CloudKitStore implements CloudStore` (`const CloudKitStore({MethodChannel channel = const MethodChannel('dev.mamy_r.kotrana/cloudkit')})`).
- Channel contract:
  - `accountStatus` → String, one of the enum names
  - `fetch` → `null` or `{"json": String, "changeTag": String}`
  - `save` with args `{"json": String, "changeTag": String?}` → `{"changeTag": String}`
  - Conflict: `FlutterError(code: "conflict", details: {"json", "changeTag"})`. Other failures: `FlutterError(code: "cloudkit_error", message: <localizedDescription>)`.

- [ ] **Step 1: Write the failing Dart tests**, mocking the channel with `TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler`:
  - status strings map to the enum, and an unknown string maps to `couldNotDetermine`
  - `fetch` null → null, and a map → `CloudSnapshot`
  - `save` passes args and returns the tag
  - a `conflict` PlatformException becomes `CloudConflict` with the server snapshot
  - other PlatformExceptions are rethrown
- [ ] **Step 2: Run** `flutter test test/features/sync/cloudkit_store_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement `CloudKitStore` (Dart).**
- [ ] **Step 4: Implement `CloudKitStore.swift`.** Use `CKContainer(identifier: "iCloud.dev.mamy-r.kotrana").privateCloudDatabase`, zone `KotranaZone`, record ID `state`. Cache `lastRecord: CKRecord?` from fetch and save.
  - **fetch:** `unknownItem` or `zoneNotFound` → nil. Otherwise read `payload` asset `fileURL` as UTF-8 and return it with `recordChangeTag`.
  - **save:**
    - If `changeTag` matches `lastRecord?.recordChangeTag`, mutate that record.
    - If `changeTag` is nil, create a new record.
    - Otherwise fetch the record: a matching tag means mutate it; a different tag means conflict with that record.
    - Write the JSON to a temp file, set `payload` = `CKAsset(fileURL:)` and `schemaVersion` = 1. Save via `CKModifyRecordsOperation` with `savePolicy = .ifServerRecordUnchanged`.
    - On `serverRecordChanged`, return a conflict from `error.serverRecord`. On `zoneNotFound`, create the zone and retry once.
  - **Registration:** register the channel in `AppDelegate` next to the url-opener channel.
- [ ] **Step 5: iOS config.**
  - Entitlements: remove `com.apple.developer.applesignin`. Add `com.apple.developer.icloud-container-identifiers` = [`iCloud.dev.mamy-r.kotrana`] and `com.apple.developer.icloud-services` = [`CloudKit`].
  - Info.plist: remove the `CFBundleURLTypes` Google reversed-client-id entry.
  - `release_ios_metadata_test.dart`: expect the CloudKit keys and container, and expect `applesignin` to be absent.
- [ ] **Step 6: Run** `flutter test test/features/sync/cloudkit_store_test.dart test/core/release_ios_metadata_test.dart && flutter build ios --debug --no-codesign`. Expected: tests PASS and the build succeeds.
- [ ] **Step 7: Commit** `feat: add CloudKit store over method channel`

### Task 5: Legacy Firestore migration

**Files:**
- Create: `lib/src/features/migration/legacy_cloud_source.dart`, `lib/src/features/migration/legacy_migration.dart`
- Test: `test/features/migration/legacy_migration_test.dart`

**Interfaces:**
- Consumes: `CloudStore` and `CloudSnapshot` (Task 3); `AppState` (Task 1).
- Produces:
  - `abstract class LegacyCloudSource { Future<void> initialize(); Future<bool> hasSignedInUser(); Future<AppState> fetchState(); Future<void> signOut(); }`
  - `LegacyCloudSource` also has `Future<String> currentUid()`.
  - `class FirebaseLegacyCloudSource implements LegacyCloudSource`. It wraps `Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform)`, `FirebaseAuth.instance`, and a `users/{uid}/data/state` read with `GetOptions(source: Source.server)`, a 20 s timeout, and a missing doc → `AppState.empty()`.
  - `enum LegacyMigrationOutcome { notNeeded, migrated, usedICloud, failed }`
  - `Future<({LegacyMigrationOutcome outcome, AppState state})> runLegacyMigration({required SharedPreferences prefs, required LegacyCloudSource legacy, required CloudStore cloud, required AppState local, required DateTime Function() clock})`. It reads and writes the `legacy_firestore_migration_v1` flag itself.

- [ ] **Step 1: Write the failing tests**, using a fake legacy source and `FakeCloudStore`:
  - `'flag already done → notNeeded, legacy untouched'`
  - `'no signed-in user → notNeeded and flag NOT set'`
  - `'initialize throws → failed, flag not set, not signed out'`
  - `'signed in, fetch throws → failed, flag not set, not signed out'`
  - `'signed in, no iCloud record → migrated, state = legacy with legacyFirebaseUid = uid and modifiedAt = clock(), flag set, signed out'`
  - `'signed in, iCloud record with same legacyFirebaseUid → usedICloud, state = iCloud state, flag set, signed out'`
  - `'signed in, unrelated iCloud record → migrated with Firestore data'` (Review Focus 6)
  - `'signed in, iCloud unavailable → treated as no record (migrated)'`
- [ ] **Step 2: Run** `flutter test test/features/migration/legacy_migration_test.dart`. Expected: FAIL.
- [ ] **Step 3: Implement both files.** The caller saves the returned state; the function doesn't write local storage.
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** `feat: add one-time Firestore to local migration`

### Task 6: Bootstrap, restore screen and lifecycle sync

**Files:**
- Modify: `lib/src/core/app_bootstrap.dart`, `lib/main.dart`, `lib/src/app/app.dart`, `lib/src/app/router.dart`, `lib/l10n/app_en.arb`, `lib/l10n/app_fr.arb`
- Create: `lib/src/features/migration/restore_screen.dart`, `lib/src/features/sync/sync_providers.dart`
- Delete: `test/core/app_bootstrap_invite_access_test.dart`
- Test: `test/core/app_bootstrap_test.dart`, `test/features/migration/restore_screen_test.dart`

**Interfaces:**
- Consumes: Tasks 1–5.
- Produces:
  - `AppBootstrapResult { AppStateRepository repository; TrainingEngineStateRepository trainingEngineStateRepository; AppState initialState; CloudStore cloudStore; bool legacyRestoreRequired; }` (the `auth` field is gone)
  - `Future<AppBootstrapResult> initializeApp({SharedPreferences? prefs, CloudStore? cloudStore, LegacyCloudSource? legacy, DateTime Function()? clock, Duration initialFetchTimeout = const Duration(seconds: 10)})`
  - `sync_providers.dart`:
    - `cloudStoreProvider` (overridden)
    - `iCloudSyncServiceProvider`, which builds the service with `readLocal: () => ref.read(appStateControllerProvider)` and `applyRemote: ref.read(appStateControllerProvider.notifier).applySyncedState`
    - `syncStatusProvider` (a `StateProvider` or stream mirroring `service.status`)
    - `legacyRestoreRequiredProvider` (`StateProvider<bool>`)
    - `legacySourceProvider`
  - `buildContainer` overrides `syncHookProvider` with the `iCloudSyncServiceProvider` instance.
  - New l10n keys:
    - `restoringData` "Restoring your training data…" / "Restauration de vos données d'entraînement…"
    - `restoreFailed` "Couldn't reach your old account. Check your connection and retry." / "Impossible de joindre votre ancien compte. Vérifiez votre connexion et réessayez."
    - `retry` "Retry" / "Réessayer" (reuse it if it already exists)
  - A successful bootstrap iCloud fetch goes through `resolveAppState` like a pull and persists `icloud_last_synced_tag` when it takes remote.

- [ ] **Step 1: Write the failing tests** (`app_bootstrap_test.dart`, with mock SharedPreferences, `FakeCloudStore` and fake legacy):
  - `'fresh install, iCloud has data → initialState is iCloud data, icloud_last_synced_tag persisted'`
  - `'fresh install, iCloud empty → initialState never written (onboarding)'`
  - `'fresh install, fetch exceeds timeout → continues with local, no synced tag'`
  - `'existing local data loads without waiting on iCloud'` (the store's fetch is never called during bootstrap)
  - `'legacy migrated → state saved to local storage'`
  - `'legacy failed with empty local → legacyRestoreRequired true'` (Review Focus 5)
  - `'legacy failed with non-empty local → legacyRestoreRequired false, local used'`
  - `'migrateMuscleNames still applied'`
- [ ] **Step 2: Write the failing widget test** `restore_screen_test.dart`: it shows the restoring message and a Retry button. Retry calls the injected migration callback. On success it navigates to `/` (or `/onboarding` when the state is still never-written); on failure it stays.
- [ ] **Step 3: Run** both tests. Expected: FAIL.
- [ ] **Step 4: Implement.**
  - Bootstrap order follows the spec: local → legacy migration → first-launch iCloud wait (only if never-written, iCloud available, and no legacy result) → `migrateMuscleNames` → save if changed.
  - Router: `legacyRestoreRequired` → `/restore`; then the existing onboarding redirect. Remove `hasSignedInUser`.
  - `app.dart`: add a `WidgetsBindingObserver` calling `iCloudSyncService.pull()` on `resumed`, plus one `pull()` after the first frame.
  - `main.dart`: no Firebase references.
- [ ] **Step 5: Run** `flutter test`. Expected: PASS.
- [ ] **Step 6: Commit** `feat: local-first bootstrap with iCloud sync and legacy restore`

### Task 7: Onboarding without sign-in

**Files:**
- Modify: `lib/src/features/onboarding/onboarding_screen.dart`
- Replace: `test/features/onboarding/onboarding_release_access_test.dart` → `test/features/onboarding/onboarding_profile_test.dart`; update `onboarding_demo_mode_test.dart` if it passes `showProfileSetup`

**Interfaces:**
- Produces: `OnboardingScreen({Key? key, bool showDemoDataButton = kDebugMode})`. The `showProfileSetup` parameter is removed.

- [ ] **Step 1: Write the failing test.** A release-mode onboarding shows `'Your name'` and `'Next'`. It does not show `Email`, `Password`, `Continue with Apple`, `Continue with Google`, or the invite-only text. Entering a name, then Next, Next, and Start training sets `userName` and routes to `/`.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Implement.** Remove `_signInWith`, the email/password controllers, `_isSigningIn`, the sign-in widgets, and the invite text; always include the profile pages.
- [ ] **Step 4: Run** `flutter test test/features/onboarding`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: onboarding without sign-in`

### Task 8: Settings: iCloud sync section and hidden import

**Files:**
- Modify: `lib/src/features/settings/settings_screen.dart`, `pubspec.yaml` (add `file_picker`), `lib/l10n/app_en.arb`, `lib/l10n/app_fr.arb`
- Delete: `lib/src/features/settings/account_deletion_service.dart`, `test/features/settings/account_deletion_service_test.dart`
- Test: `test/features/settings/settings_sync_section_test.dart`

**Interfaces:**
- Consumes: `syncStatusProvider` and `iCloudSyncServiceProvider` (Task 6); `AppStateController.replaceState` (Task 2).
- Produces: new l10n keys:
  - `iCloudSync` "iCloud sync" / "Synchronisation iCloud"
  - `syncUpToDate` "Up to date · {time}" / "À jour · {time}"
  - `syncInProgress` "Syncing…" / "Synchronisation…"
  - `iCloudUnavailable` "iCloud is off. Your data stays on this iPhone." / "iCloud est désactivé. Vos données restent sur cet iPhone."
  - `syncFailed` "Sync failed: {error}" / "Échec de la synchronisation : {error}"
  - `syncNow` "Sync now" / "Synchroniser"
  - `importDataFromFile` "Import data from file" / "Importer des données depuis un fichier"
  - `dataImported` "Data imported" / "Données importées"
  - Update `clearDataConfirm` to mention all devices: EN "This will delete all exercises and routines on all your devices. Your workout history will be kept."

- [ ] **Step 1: Write the failing widget tests:**
  - With `syncStatusProvider` overridden to `SyncUpToDate`, `SyncICloudUnavailable` and `SyncError`, the matching text shows.
  - "Sync now" calls `pushNow` then `pull` on a fake service.
  - There is no `Sign out`, `Delete account`, `Switch account` or `Continue with Apple` text.
  - A long-press on the version label shows `Import data from file`. Inject the picker through a `filePickerProvider` returning file bytes, so tests don't touch the plugin. A valid JSON calls `replaceState` with the parsed state; invalid JSON shows the error snackbar.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement.** Replace the Account section with the iCloud sync section, delete the sign-in/out/switch/delete handlers, the web-only `forceUpdateApp` button, and the auth imports. Rename `_AuthButton` to `_SettingsButton`.
- [ ] **Step 4: Run** `flutter gen-l10n && flutter test`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: iCloud sync status in settings, remove account actions`

### Task 9: Remove auth, web build and review-account tooling

**Files:**
- Delete:
  - `lib/src/features/auth/` (both files) and `test/features/auth/`
  - `lib/src/core/external_url_opener_web.dart`, `lib/src/core/utils/force_update*.dart`, `lib/src/features/notifications/rest_timer_notification_service_web.dart`
  - `integration_test/app_test.dart`, `integration_test/e2e_helpers.dart`, `test_driver/`, `tool/ci/run_web_e2e.sh`
  - `tool/seed_release_access.dart`, `tool/seed_review_account.dart`, `tool/verify_release_access.dart`, `tool/verify_firestore_rules.dart`
  - `web/` (after moving the legal pages)
  - `.github/workflows/check-app-store-capability.yml` and the Fastfile lane `check_apple_sign_in_capability`
  - `ios/fastlane/metadata/review_information/demo_user.txt`
- Move: `web/privacy.html`, `web/terms.html`, `web/support.html` → `site/`
- Modify:
  - `lib/src/core/external_url_opener.dart` and `rest_timer_notification_service.dart`: drop conditional imports and export the platform/stub file directly
  - `lib/src/features/watch/watch_sync_service.dart`, `lib/src/features/live_activity/workout_live_activity_service.dart`, `lib/src/features/workout/active_workout_screen.dart`: drop `kIsWeb` checks
  - `pubspec.yaml`: remove `google_sign_in`, `sign_in_with_apple`, `web`, the `flutter_launcher_icons` `web:` block and `flutter_native_splash` `web: true`; change the description to drop "and the web"; keep `firebase_core`, `firebase_auth`, `cloud_firestore` for migration
  - `firebase.json`: `hosting.public` = `site`; remove the `**` → `/index.html` rewrite and the `emulators` block
  - `.github/workflows/firebase-deploy.yml`: no Flutter steps, trigger only on `site/**` and `firebase.json`
  - `.github/workflows/pr-checks.yml`: delete the `e2e` job
  - `ios/fastlane/Fastfile` `metadata` lane: drop the `APP_REVIEW_DEMO_PASSWORD` requirement and pass `app_review_information: { demo_required: false }`
  - `ios/fastlane/metadata/review_information/notes.txt`: no account needed, data stays on device/iCloud, and the Settings step mentions iCloud sync instead of account/deletion
  - `ios/fastlane/metadata/en-US/description.txt`: remove any sign-in or invite mention
  - `site/privacy.html`: no account, data stored on device and in the user's private iCloud, the developer runs no server holding user data, HealthKit text unchanged
  - `lib/l10n/*.arb`: remove auth-only keys, each after grepping that it's unused
  - `test/web/web_assets_test.dart` → `test/core/legal_site_test.dart`
- Test: `test/core/legal_site_test.dart`

- [ ] **Step 1: Write the failing test** `legal_site_test.dart`. `site/privacy.html`, `site/terms.html` and `site/support.html` exist. `firebase.json` hosting public is `site` and has rewrites for `/privacy`, `/terms` and `/support`. The privacy page doesn't contain `Firebase Authentication` or `sign in`.
- [ ] **Step 2: Run** it. Expected: FAIL.
- [ ] **Step 3: Do the deletions, moves and edits above.**
- [ ] **Step 4: Verify** `grep -rn "kIsWeb\|js_interop\|package:web\|google_sign_in\|sign_in_with_apple\|authServiceProvider\|FirebaseAuth" lib test integration_test` returns hits only inside `lib/src/features/migration/legacy_cloud_source.dart`.
- [ ] **Step 5: Run** `flutter pub get && flutter analyze --no-fatal-infos && flutter test && (cd ios && pod install) && flutter build ios --release --no-codesign`. Expected: no analyzer errors, all tests pass, and the build succeeds.
- [ ] **Step 6: Commit** `chore: remove sign-in, web app and review-account tooling`

