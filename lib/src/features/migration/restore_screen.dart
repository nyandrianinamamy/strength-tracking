import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:strength_training_tracker/l10n/app_localizations.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/features/migration/legacy_migration.dart';
import 'package:strength_training_tracker/src/features/sync/sync_hook.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';

/// Runs the legacy migration against the current local state, the same path
/// bootstrap uses.
final legacyMigrationRunnerProvider =
    Provider<Future<LegacyMigrationResult> Function()>(
      (ref) =>
          () => runLegacyMigrationSafely(
            prefs: ref.read(sharedPreferencesProvider),
            legacy: ref.read(legacySourceProvider),
            cloud: ref.read(cloudStoreProvider),
            local: ref.read(appStateControllerProvider),
            clock: ref.read(clockProvider),
            saveLocal: ref.read(appStateRepositoryProvider).save,
          ),
    );

/// Shown instead of onboarding when the legacy migration failed and there is
/// no local data, so the user does not onboard over their Firestore data.
class RestoreScreen extends ConsumerStatefulWidget {
  const RestoreScreen({super.key});

  @override
  ConsumerState<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends ConsumerState<RestoreScreen> {
  bool _running = false;

  Future<void> _retry() async {
    setState(() => _running = true);
    LegacyMigrationOutcome outcome;
    try {
      final result = await ref.read(legacyMigrationRunnerProvider)();
      outcome = result.outcome;
      if (outcome == LegacyMigrationOutcome.migrated ||
          outcome == LegacyMigrationOutcome.usedICloud) {
        ref
            .read(appStateControllerProvider.notifier)
            .applySyncedState(result.state);
      }
    } catch (e) {
      debugPrint('Restore retry failed: $e');
      outcome = LegacyMigrationOutcome.failed;
    }
    if (!mounted) return;
    if (outcome == LegacyMigrationOutcome.failed) {
      setState(() => _running = false);
      return;
    }
    ref.read(legacyRestoreRequiredProvider.notifier).state = false;
    final neverWritten = ref.read(appStateControllerProvider).isNeverWritten;
    context.go(neverWritten ? '/onboarding' : '/');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.restoringData,
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Text(
                  l10n.restoreFailed,
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                if (_running)
                  const CircularProgressIndicator()
                else
                  FilledButton(onPressed: _retry, child: Text(l10n.retry)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
