# Local-first Kotrana with iCloud sync — design

Date: 2026-12-10
Status: approved 2026-12-10

## Intent

Kotrana becomes an iOS-only app without accounts. Data lives on the device and syncs between the user's own devices through their iCloud account. Firebase (Auth, Firestore, Hosting for the Flutter web app) and all sign-in UI go away. The two existing users keep all their data through a tested, one-time migration.

## Goals

- No sign-in, sign-up, sign-out, switch-account or delete-account UI anywhere.
- Onboarding keeps the profile steps (name, sex, age, weight, goal, unit) and always shows them; it ends in the app.
- App state persists locally and syncs through the user's private CloudKit database.
- Works fully offline and with iCloud signed out (local-only, with a Settings notice).
- Existing users: on first launch of the new build, their Firestore data is pulled once, saved locally and to iCloud, then Firebase is signed out. Covered by unit tests and a documented device test.
- The Flutter web app is removed.

## Non-goals

- Real-time push sync (CloudKit subscriptions / silent pushes). Sync happens on launch, on app resume and after local saves.
- Merging concurrent edits. The user confirmed two devices are never used at the same time.
- Sharing data between different iCloud users.
- Android.
- Changing the Watch app, Live Activity or HealthKit integration.

## Anti-goals (failure even if it "works")

- Any path where an existing user's Firestore data is lost or overwritten by an empty state.
- A completed workout disappearing when the user switches devices in normal sequential use.
- Breaking the privacy/terms/support URLs the App Store listing points to.

## Constraints and facts from the codebase

- All user data is one `AppState` JSON blob (`lib/src/data/models/app_state.dart`): exercises, routines, routine groups, sessions, profile and preferences. Today it is stored at Firestore `users/{uid}/data/state`, gated by `allowedEmails` invite rules.
- Training-engine state is already local (`SharedPreferencesTrainingEngineStateRepository`). It stays local and is not synced.
- `SharedPreferencesAppStateRepository` (key `strength_training_tracker_state_v1`) already exists. Today, signed-out users get a throwaway `MemoryAppStateRepository`.
- Firebase Auth persists its session in the iOS keychain across app updates, so a user who was signed in on the old build is still signed in when the new build first launches.
- Apple team `6B673XM2ST`, bundle id `dev.mamy-r.kotrana`. The Podfile platform is iOS 15.0.
- `WorkoutSession.id` is a stable string id. Sessions are deleted one at a time (`WorkoutController.deleteSession`) and all at once ("Clear workout history").

## Approaches considered

1. **CloudKit private database, one record (chosen).** One `AppState` record per user, with the JSON in a `CKAsset`. Conflicts are detected by CloudKit (`serverRecordChanged`) and resolved by last-writer-wins. About 150 lines of Swift. Needs a CloudKit container and a one-time schema deploy to production.
2. **iCloud Drive file in the ubiquity container.** Less Swift, but conflicts arrive as file versions that the app must find and resolve, sync timing is less predictable, and it depends on iCloud Drive being on.
3. **NSUbiquitousKeyValueStore.** Rejected: the 1 MB total cap will be outgrown by workout history.

The user picked option 1.

## Design

### Data model changes (`AppState`)

- `modifiedAt` (DateTime, UTC, serialized as ISO 8601). Set by `AppStateController` on every local change, including "Clear data". Missing in old JSON → epoch. Epoch means "never written on this device" (fresh install) and is what the empty-state guard checks.
- It round-trips through `toJson`/`fromJson`, and old JSON stays readable.

### Conflict rule (pure Dart function `resolveAppState`)

The user confirmed that two devices are never used at the same time. Each device persists `icloud_last_synced_tag` (the CloudKit change tag it last fetched or saved) and `icloud_local_dirty` (local edits not yet pushed). On every fetch:

- No remote record: push if local was ever written.
- Remote tag == last synced tag (remote unchanged): push if dirty.
- Legacy-origin rule: if local carries `legacyFirebaseUid` and has never synced, and the remote does not carry the same `legacyFirebaseUid`, local wins. Firestore data is never discarded for an unrelated iCloud record (for example a test account's data under the same Apple ID).
- Never synced on this device (no last synced tag), remote exists: remote wins. This covers a second device that onboarded offline. *(Planning call.)*
- Remote changed and local clean: remote wins. A stale device never overwrites newer data just because something on it stamped `modifiedAt`.
- Remote changed and local dirty (both changed, which shouldn't happen given no simultaneous use): the newer `modifiedAt` wins whole.
- Never-written guard: a state with `modifiedAt == epoch` never wins over a written one.
- Unit tested for every branch above.

`AppState` gains `legacyFirebaseUid` (String?, set only by the legacy migration).

### Storage layers

- **Local:** `SharedPreferencesAppStateRepository` becomes the source of truth on the device. `MemoryAppStateRepository` stays for tests and demo only.
- **Cloud:** `CloudKitAppStateStore` (Dart) talks to native code over a MethodChannel `dev.mamy_r.kotrana/cloudkit`:
  - `accountStatus()` → `available | noAccount | restricted | temporarilyUnavailable | couldNotDetermine`
  - `fetch()` → `{json: String, changeTag: String}` or null if there is no record
  - `save(json, changeTag?)` → `{changeTag}`, or a `conflict` error carrying the server's `{json, changeTag}`
- **Native (`ios/Runner/CloudKitStore.swift`):** container `iCloud.dev.mamy-r.kotrana`, private database, custom zone `KotranaZone`, record type `AppState`, record name `state`, fields `payload` (CKAsset of the UTF-8 JSON file) and `schemaVersion` (Int64). Saves use `savePolicy = .ifServerRecordUnchanged` and the cached server record/change tag. Uses plain `CKDatabase` async APIs (iOS 15+), not CKSyncEngine (iOS 17+).
- **`SyncedAppStateRepository`** implements `AppStateRepository`:
  - `load()` returns local immediately. Bootstrap must not block on the network.
  - `save(state)` writes local synchronously, then schedules a debounced (about 2 s) cloud push.
  - Push: `save` with the last known change tag. On conflict, apply `resolveAppState` to local and server. If local wins, retry the save with the server's change tag (up to 3 times). If the server wins, write it locally and publish it to `AppStateController`.
  - Pull: on app start (after first frame) and on `AppLifecycleState.resumed`, call `fetch` and apply `resolveAppState`. If remote wins, save it locally and update the controller. If local wins and differs, push.
  - When iCloud is unavailable, do nothing and expose the status for Settings.
- A `SyncStatus` provider (`idle | syncing | upToDate(lastSyncedAt) | iCloudUnavailable | error(message)`) drives the Settings row.

### Bootstrap (`app_bootstrap.dart`)

Order on launch:
1. Open the local repository and load the local state.
2. Run the legacy Firestore migration if needed (next section).
3. Apply `migrateMuscleNames` as today.
4. Build the container with `SyncedAppStateRepository`. The first pull runs after the UI is up.
5. First-launch gate: if local `modifiedAt == epoch` and iCloud is `available`, bootstrap awaits the first fetch (up to 10 s) while the existing loading screen shows, then routes to the dashboard (data found) or to onboarding. *(Planning call: done inside bootstrap instead of a separate router screen, same behavior.)* This stops a second or reinstalled device from onboarding over real iCloud data. If iCloud is unavailable, onboarding shows immediately. *(Builder-check call.)*

The `FirebaseAuth` field leaves `AppBootstrapResult`. `authServiceProvider` is deleted.

### Legacy migration (release N only)

Wrapped behind an interface `LegacyCloudSource { Future<bool> hasSignedInUser(); Future<AppState?> fetchState(); Future<void> signOut(); }`, with a Firebase implementation and a fake for tests.

- Runs only when the SharedPreferences flag `legacy_firestore_migration_v1` is not `done`.
- If there is no signed-in Firebase user: skip without marking `done` (a background launch from the Watch could read the keychain as empty), and continue. Only the invited users ever had cloud data, and anyone else had nothing to keep. A Firebase *init* failure is treated like a fetch failure (below), not as "done". Today's bootstrap deletes the local copy after uploading it, so Firestore is the only copy. *(Builder-check call.)*
- If a user is signed in: fetch the Firestore doc, using a cache-bypassing read (`GetOptions(source: Source.server)`) with a timeout.
  - Success: first fetch the iCloud record (if iCloud is available).
    - If the iCloud record carries `legacyFirebaseUid` equal to this Firebase uid, another device of this user already migrated. Use the iCloud data and ignore the stale Firestore copy.
    - Otherwise (no record, an unrelated record, or iCloud off), use the Firestore state with `legacyFirebaseUid` = uid and `modifiedAt` = now. The legacy-origin rule makes it win the first sync.
    - Save locally (sync pushes it to iCloud), mark `done`, sign out of Firebase. *(Builder-check call: safe whether a user has one device or several.)* The Firestore document is not deleted. It stays as a backup until Firebase is removed.
  - Failure (offline, timeout, permission): do not mark done and do not sign out. If local state is non-empty, continue with it and retry on the next launch. If local state is empty, show a blocking "Restoring your training data… / Retry" screen instead of onboarding, so the user does not onboard over their real data.
- Fallback for a user whose Firebase session is gone: `tool/export_user_state.dart` (service account, run by the developer) dumps their Firestore doc to JSON. A hidden "Import data from file" action in Settings (long-press on the version label), present in release builds of N, replaces the local state with it and stamps `modifiedAt` as now. It needs no reinstall through Xcode. *(Builder-check call.)*
- Rollout note: tell both users to update every device they use Kotrana on. Edits made in the old build after another device has migrated go only to Firestore and are not picked up.
- Release N+1 removes `LegacyCloudSource`, `firebase_core`, `firebase_auth`, `cloud_firestore`, `lib/firebase_options.dart`, `ios/Runner/GoogleService-Info.plist`, `firestore.rules` and Firebase-only tools, once both users have confirmed their data is in the new build.

### UI changes

- **Onboarding:** remove the invite-only text, the email/password fields and the Apple/Google buttons. Profile setup is always shown (the `showProfileSetup` flag goes away). The debug-only demo-data button stays.
- **Router:** drop `hasSignedInUser`. Onboarding shows when `userName` is empty, as today.
- **Settings:** the "Account" section becomes "iCloud sync": status line (up to date with time / syncing / iCloud is off, data stays on this iPhone / error with retry), plus a "Sync now" action. Remove sign-in, sign-out, switch-account and delete-account. Keep "Clear data" with its current behavior (it clears exercises, routines and groups, and keeps history and profile). The cleared state syncs to iCloud like any change, and the confirm copy says it applies on all devices. Keep "Clear workout history" and the legal links.
- **l10n:** remove unused auth strings and add the sync strings (en + fr).

### Removal of web and auth

- Delete `web/` Flutter assets, `*_web.dart` / `*_stub.dart` conditional-import pairs (`external_url_opener_web`, `force_update_web` and `force_update` if web-only, `rest_timer_notification_service_web`), and the `kIsWeb` branches.
- Delete `lib/src/features/auth/` (auth service, invite access), `account_deletion_service.dart` and their tests. Remove the `google_sign_in`, `sign_in_with_apple` and `web` packages. `connectivity_plus` stays only if still used outside auth.
- iOS: remove the Sign in with Apple entitlement and the Google reversed-client-id URL scheme. Add the iCloud entitlement (CloudKit, container `iCloud.dev.mamy-r.kotrana`).
- **Legal pages:** `privacy.html`, `terms.html` and `support.html` move to a `site/` folder and keep being served at `kotrana.mamy-r.dev/{privacy,terms,support}` by Firebase Hosting (static files only, no Flutter). The privacy policy text is updated: no account, data stored on device and in the user's iCloud, no developer-side server. Hosting is the one Firebase piece that survives N+1, unless the user moves the pages elsewhere.
- **CI:** drop the web E2E job and `tool/ci/run_web_e2e.sh`. `firebase-deploy.yml` deploys only `site/`. Remove Firestore rule verification. `integration_test/` is retargeted to the iOS simulator where practical; otherwise web-specific helpers are removed.
- **App Store:** update review notes (no account needed; delete `demo_user.txt` content), the description if it mentions sign-in, and the privacy nutrition label (manual step in App Store Connect).

### Manual steps for the developer

1. Apple Developer portal: create the iCloud container `iCloud.dev.mamy-r.kotrana` and enable iCloud/CloudKit on the App ID.
2. After the first development run, deploy the CloudKit schema to production in the CloudKit Console before the App Store/TestFlight build.
3. App Store Connect: update the privacy label and review notes.

### Testing

- **Unit:** conflict rule; `AppState` JSON round-trip with `modifiedAt` and old JSON; `SyncedAppStateRepository` with a fake cloud store (push, conflict where local wins / server wins, pull on resume, iCloud unavailable); migration with a fake `LegacyCloudSource` (no user, user + success, user + failure keeps retrying and blocks onboarding, already done, local data present at migration time).
- **Widget:** onboarding has no sign-in controls and always shows profile steps; Settings shows the sync section and no account actions.
- **Device test (documented checklist in `docs/`), required before release:**
  0. Before anything ships, export both real users' Firestore documents with the export tool as backups, and check they parse with `AppState.fromJson`.
  Use a test Apple ID (not the developer's own) on the test devices, so no test record lands in a real user's iCloud.
  1. Install the current App Store/TestFlight build on a test iPhone and sign in with a test invited account that has data.
  2. Update to the new build (TestFlight or Xcode over the top, without deleting the app).
  3. Verify all routines, exercises and history are present, Firebase is signed out, and the record exists in the CloudKit Console (development).
  4. Install on a second device with the same Apple ID and verify the data arrives.
  5. Log a workout on device A, close it, open device B and verify the workout is there. Edit on B, return to A and verify.

## Calls made after the builder check

Marked *(Builder-check call)* above: "Clear data" clears on all devices; first-launch wait for iCloud before onboarding; migration that is safe for users with several devices; Firebase init failure retries instead of skipping; import fallback reachable in the release build.

## Left to the builder

- Exact debounce interval, retry backoff and error copy.
- Whether `SyncStatus` lives in its own provider file or alongside the repository.
- Swift file structure, as long as the channel contract above holds.
