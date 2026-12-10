# iCloud migration device test and release checklist

Required before releasing the local-first iCloud build (release N). Spec: `docs/superpowers/specs/2026-12-10-local-icloud-sync-design.md`.

## 0. Backups (before anything ships)

Export both real users' Firestore documents. Backups go outside the repo and are never committed.

```
KOTRANA_FIREBASE_ACCESS_TOKEN="$(gcloud auth print-access-token)" \
  dart run tool/export_user_state.dart --uid <uid> --out ~/kotrana-backups/<date>/<uid>.json
# or all users:
KOTRANA_FIREBASE_ACCESS_TOKEN="$(gcloud auth print-access-token)" \
  dart run tool/export_user_state.dart --all-allowed --out ~/kotrana-backups/<date>
```

- [ ] Both exports exist.
- [ ] Each parses with `AppState.fromJson`.
- [ ] Each has `legacyFirebaseUid` set to its uid. Redo any export made before the tool added it.
- [ ] Exercise, routine and session counts are non-zero.

## Device test

Use a test Apple ID (not the developer's own) on the test devices, so no test record lands in a real user's iCloud.

Builds run from Xcode use the CloudKit **development** environment. TestFlight and App Store builds use **production**. A record in one environment is not visible in the other.

### A. Xcode-run build (development)

1. [ ] Install the current App Store/TestFlight build on a test iPhone and sign in with a test invited account that has data.
2. [ ] Run the new build from Xcode over the top, without deleting the app.
3. [ ] Verify all routines, exercises and history are present, Firebase is signed out, and the record exists in the CloudKit Console under the **development** environment.

### B. Deploy the schema

4. [ ] In the CloudKit Console, deploy the schema created by step 3 to production. A TestFlight build cannot save the record until this is done.

### C. TestFlight build (production)

5. [ ] Install the current App Store/TestFlight build on a test iPhone (a second one, or the first after deleting the app) and sign in with a test invited account that has data.
6. [ ] Update to the new TestFlight build, without deleting the app.
7. [ ] Verify all routines, exercises and history are present, Firebase is signed out, and the record exists in the CloudKit Console under the **production** environment.
8. [ ] Install the TestFlight build on a second device with the same Apple ID and verify the data arrives.
9. [ ] Log a workout on device A, lock it straight away, open device B and verify the workout is there. Edit on B, return to A and verify.

## Native CloudKit checks

Run against the development CloudKit environment with a test Apple ID.

1. [ ] First save with no `KotranaZone` zone: the zone is created and the `state` record is saved.
2. [ ] Save with a stale change tag: the save is rejected as a conflict and the conflict rule resolves it.
3. [ ] Delete the `state` record in the CloudKit Console, then save from the app: the record is created again.
4. [ ] Fetch round-trip: the fetched `payload` matches the saved JSON and `schemaVersion` is `1`.
5. [ ] Sign out of iCloud on the device: Settings shows that iCloud is off and data stays on this iPhone.

## Manual steps for the developer

1. [ ] Create the iCloud container `iCloud.dev.mamy-r.kotrana` in the Apple Developer portal and enable iCloud (CloudKit) on `dev.mamy-r.kotrana`.
2. [ ] Regenerate the match profiles: `bundle exec fastlane match appstore --force` and the development equivalent (`bundle exec fastlane match development --force`).
3. [ ] After the first development run, deploy the CloudKit schema to production in the CloudKit Console, before any TestFlight or App Store build is tested (device test step 4).
4. [ ] Update the App Store Connect privacy label (and review notes: no account needed).
5. [ ] Ask both users to update every device they use Kotrana on. Edits made in the old build after another device has migrated go only to Firestore and are not picked up.

## Release N+1 cleanup

Once both users have confirmed their data is in the new build, remove:

- `LegacyCloudSource`
- `firebase_core`, `firebase_auth`, `cloud_firestore`
- `lib/firebase_options.dart`
- `ios/Runner/GoogleService-Info.plist`
- `firestore.rules`
- Firebase-only tools

Firebase Hosting for `site/` stays unless the legal pages move elsewhere.
