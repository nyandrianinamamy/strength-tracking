import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';

import 'fake_cloud_store.dart';

/// Overrides for widget tests that pump the full app, which pulls from iCloud
/// after the first frame. The default store reports iCloud as unavailable, so
/// the pull does nothing.
List<Override> syncTestOverrides(SharedPreferences prefs, {CloudStore? store}) {
  return [
    sharedPreferencesProvider.overrideWithValue(prefs),
    cloudStoreProvider.overrideWithValue(
      store ??
          (FakeCloudStore()
            ..accountStatusResult = CloudAccountStatus.noAccount),
    ),
  ];
}
