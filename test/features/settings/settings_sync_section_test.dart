import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:strength_training_tracker/l10n/app_localizations.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/core/theme/app_theme.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/features/settings/settings_screen.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';

import '../sync/fake_cloud_store.dart';

class _FakeSyncService extends ICloudSyncService {
  _FakeSyncService(SharedPreferences prefs, {this.pullThrows = false})
    : super(
        store: FakeCloudStore(),
        prefs: prefs,
        readLocal: AppState.empty,
        applyRemote: (_) {},
      );

  final bool pullThrows;
  final List<String> calls = [];

  @override
  Future<void> pull() async {
    calls.add('pull');
    if (pullThrows) throw Exception('offline');
  }

  @override
  Future<void> pushNow() async {
    calls.add('pushNow');
  }
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    PackageInfo.setMockInitialValues(
      appName: 'Kotrana',
      packageName: 'dev.mamy_r.kotrana',
      version: '1.2.3',
      buildNumber: '45',
      buildSignature: '',
    );
  });

  Future<ProviderContainer> pumpSettings(
    WidgetTester tester, {
    SyncStatus status = const SyncIdle(),
    _FakeSyncService? service,
    Future<Uint8List?> Function()? picker,
    AppState? initial,
  }) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final repository = MemoryAppStateRepository(
      initialState: initial ?? AppState.empty().copyWith(userName: 'Sam'),
    );
    final container = ProviderContainer(
      overrides: [
        appStateRepositoryProvider.overrideWithValue(repository),
        initialAppStateProvider.overrideWithValue(repository.state),
        iCloudSyncServiceProvider.overrideWithValue(
          service ?? _FakeSyncService(prefs),
        ),
        syncStatusProvider.overrideWithValue(status),
        filePickerProvider.overrideWithValue(picker ?? () async => null),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Future<void> openImportAction(WidgetTester tester) async {
    final version = find.text('v1.2.3+45');
    await tester.ensureVisible(version);
    await tester.pumpAndSettle();
    await tester.longPress(version);
    await tester.pumpAndSettle();
  }

  Future<void> startImport(WidgetTester tester) async {
    await openImportAction(tester);
    await tester.tap(find.text('Import data from file'));
    await tester.pumpAndSettle();
  }

  const confirmText =
      "This replaces all your data on every device with the file's contents.";

  Uint8List encode(Object json) =>
      Uint8List.fromList(utf8.encode(jsonEncode(json)));

  testWidgets('shows the up-to-date status with the time', (tester) async {
    await pumpSettings(
      tester,
      status: SyncUpToDate(DateTime.utc(2026, 12, 10, 9, 30)),
    );

    expect(find.text('iCloud sync'), findsOneWidget);
    expect(find.textContaining('Up to date · '), findsOneWidget);
  });

  testWidgets('shows the syncing status', (tester) async {
    await pumpSettings(tester, status: const SyncInProgress());

    expect(find.text('Syncing…'), findsOneWidget);
  });

  testWidgets('shows that iCloud is off', (tester) async {
    await pumpSettings(tester, status: const SyncICloudUnavailable());

    expect(
      find.text('iCloud is off. Your data stays on this iPhone.'),
      findsOneWidget,
    );
  });

  testWidgets('shows a sync error without the raw message', (tester) async {
    await pumpSettings(
      tester,
      status: const SyncError('PlatformException(CKError 4)'),
    );

    expect(find.text('Sync failed'), findsOneWidget);
    expect(find.textContaining('CKError'), findsNothing);
  });

  testWidgets('Sync now pulls once', (tester) async {
    final service = _FakeSyncService(prefs);
    await pumpSettings(tester, service: service);

    final button = find.text('Sync now');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(service.calls, ['pull']);
  });

  testWidgets('has no account actions', (tester) async {
    await pumpSettings(tester);

    expect(find.text('Sign out'), findsNothing);
    expect(find.text('Delete account'), findsNothing);
    expect(find.text('Delete Account'), findsNothing);
    expect(find.textContaining('Switch account'), findsNothing);
    expect(find.textContaining('Switch Account'), findsNothing);
    expect(find.text('Continue with Apple'), findsNothing);
    expect(find.text('Continue with Google'), findsNothing);
  });

  testWidgets('long-pressing the version shows the import action', (
    tester,
  ) async {
    await pumpSettings(tester);
    expect(find.text('Import data from file'), findsNothing);

    await openImportAction(tester);

    expect(find.text('Import data from file'), findsOneWidget);
  });

  testWidgets('importing a valid file asks, then pulls and replaces', (
    tester,
  ) async {
    final imported = AppState.empty().copyWith(
      userName: 'Imported',
      fitnessGoal: 'strength',
    );
    final service = _FakeSyncService(prefs);
    final container = await pumpSettings(
      tester,
      service: service,
      picker: () async => encode(imported.toJson()),
    );

    await startImport(tester);

    expect(find.text(confirmText), findsOneWidget);
    expect(container.read(appStateControllerProvider).userName, 'Sam');
    expect(service.calls, isEmpty);

    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();

    final state = container.read(appStateControllerProvider);
    expect(state.userName, 'Imported');
    expect(state.fitnessGoal, 'strength');
    expect(service.calls, ['pull']);
    expect(find.text('Data imported'), findsOneWidget);
  });

  testWidgets('importing a file keeps its legacyFirebaseUid', (tester) async {
    final imported = AppState.empty().copyWith(
      userName: 'Imported',
      legacyFirebaseUid: 'uid-123',
    );
    final container = await pumpSettings(
      tester,
      picker: () async => encode(imported.toJson()),
    );

    await startImport(tester);
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();

    final state = container.read(appStateControllerProvider);
    expect(state.userName, 'Imported');
    expect(state.legacyFirebaseUid, 'uid-123');
  });

  testWidgets('cancelling the confirmation changes nothing', (tester) async {
    final service = _FakeSyncService(prefs);
    final container = await pumpSettings(
      tester,
      service: service,
      picker: () async =>
          encode(AppState.empty().copyWith(userName: 'Imported').toJson()),
    );

    await startImport(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(container.read(appStateControllerProvider).userName, 'Sam');
    expect(service.calls, isEmpty);
    expect(find.text('Data imported'), findsNothing);
  });

  testWidgets('import still replaces the state when the pull fails', (
    tester,
  ) async {
    final container = await pumpSettings(
      tester,
      service: _FakeSyncService(prefs, pullThrows: true),
      picker: () async =>
          encode(AppState.empty().copyWith(userName: 'Imported').toJson()),
    );

    await startImport(tester);
    await tester.tap(find.text('Import'));
    await tester.pumpAndSettle();

    expect(container.read(appStateControllerProvider).userName, 'Imported');
    expect(find.text('Data imported'), findsOneWidget);
  });

  for (final (name, content) in [
    ('broken JSON', '[1, 2'),
    ('a JSON list', '[1, 2]'),
    ('an empty object', '{}'),
    ('an object missing sessions', '{"exercises": [], "routines": []}'),
    (
      'an object with a non-list field',
      '{"exercises": [], "routines": {}, "sessions": []}',
    ),
  ]) {
    testWidgets('importing $name shows an error and keeps state', (
      tester,
    ) async {
      final service = _FakeSyncService(prefs);
      final container = await pumpSettings(
        tester,
        service: service,
        picker: () async => Uint8List.fromList(utf8.encode(content)),
      );

      await startImport(tester);

      expect(find.text(confirmText), findsNothing);
      expect(container.read(appStateControllerProvider).userName, 'Sam');
      expect(find.text("Couldn't read this file."), findsOneWidget);
      expect(service.calls, isEmpty);
    });
  }

  testWidgets('cancelling the picker changes nothing', (tester) async {
    final service = _FakeSyncService(prefs);
    final container = await pumpSettings(tester, service: service);

    await startImport(tester);

    expect(container.read(appStateControllerProvider).userName, 'Sam');
    expect(service.calls, isEmpty);
    expect(find.text('Data imported'), findsNothing);
  });
}
