import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:strength_training_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/core/external_url_opener.dart';
import 'package:strength_training_tracker/src/core/legal_links.dart';
import 'package:strength_training_tracker/src/core/theme/app_colors.dart';
import 'package:strength_training_tracker/src/data/models/app_state.dart';
import 'package:strength_training_tracker/src/data/seed/demo_seed_data.dart';
import 'package:strength_training_tracker/src/features/sync/icloud_sync_service.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';
import 'package:strength_training_tracker/src/features/training_engine/healthkit_data_source.dart';
import 'package:strength_training_tracker/src/shared/widgets/common_widgets.dart';

/// Opens the system file picker and returns the chosen file's bytes, or null
/// when the user cancels. Overridden in tests.
final filePickerProvider = Provider<Future<Uint8List?> Function()>(
  (ref) => () async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return null;
    return result.files.single.bytes;
  },
);

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late TextEditingController _nameController;
  late TextEditingController _ageController;
  late TextEditingController _weightController;

  Timer? _nameDebounce;

  @override
  void initState() {
    super.initState();
    final state = ref.read(appStateControllerProvider);
    _nameController = TextEditingController(text: state.userName);
    _ageController = TextEditingController(
      text: state.age != null ? '${state.age}' : '',
    );
    _weightController = TextEditingController(
      text: state.weight != null ? '${state.weight}' : '',
    );
    _syncHealthKitStatus();
  }

  /// Sync the toggle with actual HealthKit authorization status on iOS.
  Future<void> _syncHealthKitStatus() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final state = ref.read(appStateControllerProvider);
    if (!state.healthKitEnabled) return;
    // If user had previously enabled it, verify we still have access
    final authorized = await const HealthKitDataSource().requestAuthorization();
    if (!authorized && mounted) {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(healthKitEnabled: false));
    }
  }

  @override
  void dispose() {
    _nameDebounce?.cancel();
    _nameController.dispose();
    _ageController.dispose();
    _weightController.dispose();
    super.dispose();
  }

  void _onNameChanged(String value) {
    _nameDebounce?.cancel();
    _nameDebounce = Timer(const Duration(milliseconds: 500), () {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(userName: value));
    });
  }

  void _onAgeChanged(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(clearAge: true));
      return;
    }
    final parsed = int.tryParse(trimmed);
    if (parsed != null && parsed > 0) {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(age: parsed));
    }
  }

  void _onWeightChanged(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(clearWeight: true));
      return;
    }
    final parsed = double.tryParse(trimmed);
    if (parsed != null && parsed > 0) {
      ref
          .read(appStateControllerProvider.notifier)
          .updateState((s) => s.copyWith(weight: parsed));
    }
  }

  Future<void> _syncNow() async {
    await ref.read(iCloudSyncServiceProvider).pull();
  }

  Future<void> _showImportAction() async {
    final l10n = AppLocalizations.of(context)!;
    final chosen = await showModalBottomSheet<bool>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.file_open_outlined),
          title: Text(l10n.importDataFromFile),
          onTap: () => Navigator.pop(sheetContext, true),
        ),
      ),
    );
    if (chosen == true && mounted) await _importFromFile();
  }

  /// Parses a Kotrana JSON export. Throws when the file is not one:
  /// [AppState.fromJson] defaults every missing field, so an unrelated JSON
  /// object would otherwise import as an empty state.
  static AppState _parseExport(Uint8List bytes) {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map<String, dynamic> ||
        json['exercises'] is! List ||
        json['routines'] is! List ||
        json['sessions'] is! List) {
      throw const FormatException('Not a Kotrana export');
    }
    return AppState.fromJson(json);
  }

  /// Hidden fallback: replaces the whole state with a JSON export.
  Future<void> _importFromFile() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final controller = ref.read(appStateControllerProvider.notifier);
    final syncService = ref.read(iCloudSyncServiceProvider);

    final bytes = await ref.read(filePickerProvider)();
    if (bytes == null) return;

    final AppState imported;
    try {
      imported = _parseExport(bytes);
    } catch (e) {
      debugPrint('Import failed: $e');
      if (mounted) {
        messenger.showSnackBar(SnackBar(content: Text(l10n.importFailed)));
      }
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.importDataFromFile),
        content: Text(l10n.importReplaceConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: Text(l10n.importConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    // Pull first so the import is stamped after whatever iCloud holds and
    // wins the next sync.
    try {
      await syncService.pull();
    } catch (e) {
      debugPrint('Pull before import failed: $e');
    }

    controller.replaceState(imported);
    if (mounted) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.dataImported)));
    }
  }

  Future<void> _openLegalLink(Uri url) async {
    try {
      await const ExternalUrlOpener().open(url);
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.failedError('$e'))));
    }
  }

  String? _syncStatusText(AppLocalizations l10n, SyncStatus status) {
    return switch (status) {
      SyncIdle() => null,
      SyncInProgress() => l10n.syncInProgress,
      SyncUpToDate(:final at) => l10n.syncUpToDate(
        TimeOfDay.fromDateTime(at.toLocal()).format(context),
      ),
      SyncICloudUnavailable() => l10n.iCloudUnavailable,
      SyncError() => l10n.syncFailed,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(appStateControllerProvider);
    final syncStatus = ref.watch(syncStatusProvider);
    ref.listen(syncStatusProvider, (_, next) {
      // The raw message stays out of the UI.
      if (next is SyncError) debugPrint('iCloud sync error: ${next.message}');
    });

    // Resync text controllers when state changes externally
    // (e.g., iCloud sync or an import replaces the state).
    // Compare parsed values (not strings) for numeric fields to avoid
    // overwriting mid-edit — e.g. user types "7" → state becomes 7.0 →
    // "7" != "7.0" would cause a spurious overwrite.
    ref.listen(appStateControllerProvider, (_, next) {
      if (_nameController.text != next.userName) {
        _nameDebounce?.cancel();
        _nameController.text = next.userName;
      }
      if (int.tryParse(_ageController.text.trim()) != next.age) {
        _ageController.text = next.age != null ? '${next.age}' : '';
      }
      if (double.tryParse(_weightController.text.trim()) != next.weight) {
        _weightController.text = next.weight != null ? '${next.weight}' : '';
      }
    });

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ---------------------------------------------------------------
            // Profile section
            // ---------------------------------------------------------------
            const SizedBox(height: 24),
            PageSection(
              title: l10n.profile,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Name
                  TextField(
                    controller: _nameController,
                    decoration: InputDecoration(labelText: l10n.yourName),
                    onChanged: _onNameChanged,
                  ),
                  const SizedBox(height: 16),

                  // Sex
                  Text(
                    l10n.sex,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'male',
                        label: Text(l10n.male),
                        icon: const Icon(Icons.male, size: 18),
                      ),
                      ButtonSegment(
                        value: 'female',
                        label: Text(l10n.female),
                        icon: const Icon(Icons.female, size: 18),
                      ),
                    ],
                    selected: {state.sex},
                    onSelectionChanged: (values) {
                      ref
                          .read(appStateControllerProvider.notifier)
                          .updateState((s) => s.copyWith(sex: values.first));
                    },
                  ),
                  const SizedBox(height: 16),

                  // Age
                  TextField(
                    controller: _ageController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: l10n.age,
                      suffixText: l10n.years,
                    ),
                    onChanged: _onAgeChanged,
                  ),
                  const SizedBox(height: 16),

                  // Weight
                  TextField(
                    controller: _weightController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: l10n.weight,
                      suffixText: state.preferredUnit.toUpperCase(),
                    ),
                    onChanged: _onWeightChanged,
                  ),
                  const SizedBox(height: 16),

                  // Fitness Goal
                  Text(
                    l10n.fitnessGoal,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children:
                        [
                          ('strength', l10n.goalStrength),
                          ('hypertrophy', l10n.goalHypertrophy),
                          ('endurance', l10n.goalEndurance),
                          ('weight_loss', l10n.goalWeightLoss),
                          ('general_fitness', l10n.goalGeneralFitness),
                        ].map((entry) {
                          final value = entry.$1;
                          final label = entry.$2;
                          final isSelected = state.fitnessGoal == value;
                          return ChoiceChip(
                            label: Text(label),
                            selected: isSelected,
                            onSelected: (selected) {
                              ref
                                  .read(appStateControllerProvider.notifier)
                                  .updateState(
                                    (s) => s.copyWith(
                                      fitnessGoal: isSelected ? '' : value,
                                    ),
                                  );
                            },
                          );
                        }).toList(),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // ---------------------------------------------------------------
            // Preferences section
            // ---------------------------------------------------------------
            PageSection(
              title: l10n.preferences,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Unit
                  Text(
                    l10n.unitPreference,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'kg', label: Text('KG')),
                      ButtonSegment(value: 'lbs', label: Text('LBS')),
                    ],
                    selected: {state.preferredUnit},
                    onSelectionChanged: (values) {
                      ref
                          .read(appStateControllerProvider.notifier)
                          .updateState(
                            (s) => s.copyWith(preferredUnit: values.first),
                          );
                    },
                  ),
                  const SizedBox(height: 20),

                  // Weekly training target
                  Text(
                    l10n.weeklyTrainingTarget,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.weeklyTrainingTargetDetail,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: context.appColors.subtleText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: List.generate(6, (index) {
                      final days = index + 1;
                      return ChoiceChip(
                        label: Text(l10n.daysPerWeek(days)),
                        selected: state.weeklyTrainingTargetDays == days,
                        onSelected: (selected) {
                          if (!selected) return;
                          ref
                              .read(appStateControllerProvider.notifier)
                              .updateState(
                                (s) =>
                                    s.copyWith(weeklyTrainingTargetDays: days),
                              );
                        },
                      );
                    }),
                  ),
                  const SizedBox(height: 20),

                  // Language
                  Text(
                    l10n.language,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(value: '', label: Text(l10n.autoLabel)),
                      const ButtonSegment(value: 'en', label: Text('EN')),
                      const ButtonSegment(value: 'fr', label: Text('FR')),
                    ],
                    selected: {state.preferredLanguage},
                    onSelectionChanged: (values) {
                      ref
                          .read(appStateControllerProvider.notifier)
                          .updateState(
                            (s) => s.copyWith(preferredLanguage: values.first),
                          );
                    },
                  ),
                  const SizedBox(height: 20),

                  // Theme
                  Text(
                    l10n.themeLabel,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: [
                      ButtonSegment(value: '', label: Text(l10n.autoLabel)),
                      const ButtonSegment(
                        value: 'light',
                        label: Icon(Icons.light_mode, size: 18),
                      ),
                      const ButtonSegment(
                        value: 'dark',
                        label: Icon(Icons.dark_mode, size: 18),
                      ),
                    ],
                    selected: {state.preferredTheme},
                    onSelectionChanged: (values) {
                      ref
                          .read(appStateControllerProvider.notifier)
                          .updateState(
                            (s) => s.copyWith(preferredTheme: values.first),
                          );
                    },
                  ),
                ],
              ),
            ),

            // ---------------------------------------------------------------
            // Integrations section (iOS only)
            // ---------------------------------------------------------------
            if (defaultTargetPlatform == TargetPlatform.iOS) ...[
              const SizedBox(height: 32),
              PageSection(
                title: l10n.integrations,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.appleHealth,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.sleepAndHrv),
                      subtitle: Text(
                        l10n.sleepHrvDescription,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: context.appColors.subtleText,
                        ),
                      ),
                      value: state.healthKitEnabled,
                      onChanged: (enabled) async {
                        if (enabled) {
                          final authorized = await const HealthKitDataSource()
                              .requestAuthorization();
                          if (!mounted) return;
                          ref
                              .read(appStateControllerProvider.notifier)
                              .updateState(
                                (s) => s.copyWith(healthKitEnabled: authorized),
                              );
                        } else {
                          ref
                              .read(appStateControllerProvider.notifier)
                              .updateState(
                                (s) => s.copyWith(healthKitEnabled: false),
                              );
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 32),

            // ---------------------------------------------------------------
            // iCloud sync section
            // ---------------------------------------------------------------
            PageSection(
              title: l10n.iCloudSync,
              child: Column(
                children: [
                  if (_syncStatusText(l10n, syncStatus) case final text?) ...[
                    Text(
                      text,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: syncStatus is SyncError
                            ? Theme.of(context).colorScheme.error
                            : context.appColors.subtleText,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  _SettingsButton(
                    icon: Icons.sync_rounded,
                    label: l10n.syncNow,
                    onTap: _syncNow,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // ---------------------------------------------------------------
            // Data section
            // ---------------------------------------------------------------
            PageSection(
              title: l10n.data,
              child: Column(
                children: [
                  if (kDebugMode) ...[
                    _SettingsButton(
                      icon: Icons.download_rounded,
                      label: l10n.loadSampleData,
                      onTap: () {
                        final sample = DemoSeedData.initialState();
                        ref
                            .read(appStateControllerProvider.notifier)
                            .updateState(
                              (s) => s.copyWith(
                                exercises: [
                                  ...s.exercises,
                                  ...sample.exercises,
                                ],
                                routines: [...s.routines, ...sample.routines],
                                routineGroups: [
                                  ...s.routineGroups,
                                  ...sample.routineGroups,
                                ],
                                activeRoutineGroupId:
                                    s.activeRoutineGroupId ??
                                    sample.activeRoutineGroupId,
                              ),
                            );
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(l10n.sampleDataLoaded)),
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                  ],
                  _SettingsButton(
                    icon: Icons.delete_outline_rounded,
                    label: l10n.clearData,
                    onTap: () {
                      showDialog(
                        context: context,
                        builder: (dialogContext) => AlertDialog(
                          title: Text(l10n.clearDataTitle),
                          content: Text(l10n.clearDataConfirm),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              child: Text(l10n.cancel),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(dialogContext);
                                ref
                                    .read(appStateControllerProvider.notifier)
                                    .updateState(
                                      (s) => s.copyWith(
                                        exercises: [],
                                        routines: [],
                                        routineGroups: [],
                                        sessions: [],
                                        clearActiveRoutineGroupId: true,
                                      ),
                                    );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(l10n.dataCleared)),
                                );
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: Theme.of(
                                  context,
                                ).colorScheme.error,
                              ),
                              child: Text(l10n.clear),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  _SettingsButton(
                    icon: Icons.history_rounded,
                    label: l10n.clearWorkoutHistory,
                    onTap: () {
                      showDialog(
                        context: context,
                        builder: (dialogContext) => AlertDialog(
                          title: Text(l10n.clearWorkoutHistoryConfirm),
                          content: Text(l10n.clearWorkoutHistoryMessage),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialogContext),
                              child: Text(l10n.cancel),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(dialogContext);
                                ref
                                    .read(appStateControllerProvider.notifier)
                                    .updateState(
                                      (s) => s.copyWith(
                                        sessions: [],
                                        routineGroups: s.routineGroups
                                            .map(
                                              (group) => group.copyWith(
                                                pendingRoutineIds:
                                                    group.routineIds,
                                              ),
                                            )
                                            .toList(),
                                      ),
                                    );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(l10n.workoutHistoryCleared),
                                  ),
                                );
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: Theme.of(
                                  context,
                                ).colorScheme.error,
                              ),
                              child: Text(l10n.clear),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // ---------------------------------------------------------------
            // Legal section
            // ---------------------------------------------------------------
            PageSection(
              title: l10n.legal,
              child: Column(
                children: [
                  _SettingsButton(
                    icon: Icons.privacy_tip_outlined,
                    label: l10n.privacyPolicy,
                    onTap: () => _openLegalLink(kotranaPrivacyPolicyUrl),
                  ),
                  const SizedBox(height: 12),
                  _SettingsButton(
                    icon: Icons.article_outlined,
                    label: l10n.termsOfUse,
                    onTap: () => _openLegalLink(kotranaTermsUrl),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 32),

            // ---------------------------------------------------------------
            // App version
            // ---------------------------------------------------------------
            FutureBuilder<PackageInfo>(
              future: PackageInfo.fromPlatform(),
              builder: (context, snapshot) {
                final version = snapshot.data;
                if (version == null) return const SizedBox.shrink();
                // Long-press opens the hidden "Import data from file" action.
                return Center(
                  child: GestureDetector(
                    onLongPress: _showImportAction,
                    child: Text(
                      'v${version.version}+${version.buildNumber}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: context.appColors.subtleText,
                        fontSize: 11,
                      ),
                    ),
                  ),
                );
              },
            ),

            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

class _SettingsButton extends StatelessWidget {
  const _SettingsButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }
}
