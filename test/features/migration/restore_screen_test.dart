import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:strength_training_tracker/l10n/app_localizations.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/repository/app_state_repository.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/migration/restore_screen.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';

typedef MigrationResult = ({LegacyMigrationOutcome outcome, AppState state});

void main() {
  late ProviderContainer container;
  late int runCount;
  late Future<MigrationResult> Function() nextResult;

  Future<void> pumpRestore(WidgetTester tester) async {
    final repository = MemoryAppStateRepository(initialState: AppState.empty());
    runCount = 0;
    container = ProviderContainer(
      overrides: [
        appStateRepositoryProvider.overrideWithValue(repository),
        initialAppStateProvider.overrideWithValue(AppState.empty()),
        legacyRestoreRequiredProvider.overrideWith((ref) => true),
        legacyMigrationRunnerProvider.overrideWithValue(() {
          runCount++;
          return nextResult();
        }),
      ],
    );
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: '/restore',
      routes: [
        GoRoute(
          path: '/restore',
          builder: (context, state) => const RestoreScreen(),
        ),
        GoRoute(path: '/', builder: (context, state) => const Text('HOME')),
        GoRoute(
          path: '/onboarding',
          builder: (context, state) => const Text('ONBOARDING'),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the restoring message and a Retry button', (tester) async {
    nextResult = () async => throw StateError('unused');
    await pumpRestore(tester);

    expect(find.text('Restoring your training data…'), findsOneWidget);
    expect(
      find.text(
        "Couldn't reach your old account. Check your connection and retry.",
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
    expect(runCount, 0);
  });

  testWidgets('Retry success applies the state and navigates home', (
    tester,
  ) async {
    final migrated = AppState.empty().copyWith(
      userName: 'Firestore user',
      legacyFirebaseUid: 'uid-1',
      modifiedAt: DateTime.utc(2026, 12, 10),
    );
    nextResult = () async =>
        (outcome: LegacyMigrationOutcome.migrated, state: migrated);
    await pumpRestore(tester);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(runCount, 1);
    expect(find.text('HOME'), findsOneWidget);
    final state = container.read(appStateControllerProvider);
    expect(state.userName, 'Firestore user');
    // applySyncedState keeps the migrated modifiedAt.
    expect(state.modifiedAt, DateTime.utc(2026, 12, 10));
    expect(container.read(legacyRestoreRequiredProvider), isFalse);
  });

  testWidgets('Retry success with a never-written state goes to onboarding', (
    tester,
  ) async {
    nextResult = () async =>
        (outcome: LegacyMigrationOutcome.notNeeded, state: AppState.empty());
    await pumpRestore(tester);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('ONBOARDING'), findsOneWidget);
    expect(container.read(legacyRestoreRequiredProvider), isFalse);
  });

  testWidgets('Retry failure stays on the restore screen', (tester) async {
    nextResult = () async =>
        (outcome: LegacyMigrationOutcome.failed, state: AppState.empty());
    await pumpRestore(tester);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(runCount, 1);
    expect(find.text('Restoring your training data…'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(container.read(legacyRestoreRequiredProvider), isTrue);
    expect(container.read(appStateControllerProvider).isNeverWritten, isTrue);
  });

  testWidgets('Retry that throws stays on the restore screen', (tester) async {
    nextResult = () async => throw Exception('boom');
    await pumpRestore(tester);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('Retry'), findsOneWidget);
    expect(container.read(legacyRestoreRequiredProvider), isTrue);
  });
}
