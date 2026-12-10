import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/src/app/app.dart';
import 'package:strength_training_tracker/src/core/app_bootstrap.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/features/dashboard/dashboard_screen.dart';
import 'package:strength_training_tracker/src/features/onboarding/onboarding_screen.dart';
import 'package:strength_training_tracker/src/features/sync/cloud_store.dart';

import '../features/migration/fake_legacy_cloud_source.dart';
import '../features/sync/fake_cloud_store.dart';

/// [FakeCloudStore] whose first fetch waits until [release] is called.
class GatedFetchCloudStore extends FakeCloudStore {
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<CloudSnapshot?> fetch() async {
    fetchCount++;
    await _gate.future;
    return record;
  }
}

void main() {
  testWidgets(
    'iCloud data arriving after the bootstrap timeout moves the user off '
    'onboarding',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final origHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.toString().contains('overflowed')) return;
        origHandler?.call(details);
      };
      addTearDown(() => FlutterError.onError = origHandler);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = GatedFetchCloudStore();
      store.externalWrite(
        jsonEncode(
          AppState.empty()
              .copyWith(
                userName: 'From iCloud',
                modifiedAt: DateTime.utc(2026, 11, 1),
              )
              .toJson(),
        ),
      );

      final result = (await tester.runAsync(
        () => initializeApp(
          prefs: prefs,
          cloudStore: store,
          legacy: FakeLegacyCloudSource(signedIn: false),
          initialFetchTimeout: const Duration(milliseconds: 20),
        ),
      ))!;
      expect(result.initialState.isNeverWritten, isTrue);
      final container = buildContainer(result);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const StrengthTrainingApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingScreen), findsOneWidget);

      store.release();
      await tester.pumpAndSettle();

      expect(find.byType(OnboardingScreen), findsNothing);
      expect(find.byType(DashboardScreen), findsOneWidget);
    },
  );
}
