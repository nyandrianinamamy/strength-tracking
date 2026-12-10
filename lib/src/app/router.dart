import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:strength_training_tracker/src/core/app_state_controller.dart';
import 'package:strength_training_tracker/src/core/debug_surface.dart';
import 'package:strength_training_tracker/src/features/dashboard/dashboard_screen.dart';
import 'package:strength_training_tracker/src/features/exercises/exercise_editor_screen.dart';
import 'package:strength_training_tracker/src/features/exercises/exercises_screen.dart';
import 'package:strength_training_tracker/src/features/migration/restore_screen.dart';
import 'package:strength_training_tracker/src/features/onboarding/onboarding_screen.dart';
import 'package:strength_training_tracker/src/features/progress/progress_screen.dart';
import 'package:strength_training_tracker/src/features/training_engine/training_engine_debug_screen.dart';
import 'package:strength_training_tracker/src/features/routines/routine_editor_screen.dart';
import 'package:strength_training_tracker/src/features/routines/routine_group_editor_screen.dart';
import 'package:strength_training_tracker/src/features/routines/routine_groups_screen.dart';
import 'package:strength_training_tracker/src/features/routines/routines_screen.dart';
import 'package:strength_training_tracker/src/features/workout/active_workout_screen.dart';
import 'package:strength_training_tracker/src/features/workout/workout_summary_screen.dart';
import 'package:strength_training_tracker/src/features/settings/settings_screen.dart';
import 'package:strength_training_tracker/src/features/smart_planner/smart_planner_screen.dart';
import 'package:strength_training_tracker/src/features/sync/sync_providers.dart';
import 'package:strength_training_tracker/src/shared/widgets/app_shell_scaffold.dart';

final appRouterProvider = Provider<GoRouter>((ref) {
  // Re-run the redirect when its inputs change outside navigation, e.g. a
  // late iCloud fetch fills a never-written state while onboarding shows.
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);
  ref.listen<bool>(
    appStateControllerProvider.select((s) => s.userName.isEmpty),
    (_, _) => refresh.value++,
  );
  ref.listen<bool>(legacyRestoreRequiredProvider, (_, _) => refresh.value++);

  return GoRouter(
    refreshListenable: refresh,
    redirect: (context, state) {
      final location = state.uri.toString();
      final isRestore = location == '/restore';
      if (ref.read(legacyRestoreRequiredProvider)) {
        return isRestore ? null : '/restore';
      }
      final appState = ref.read(appStateControllerProvider);
      final isOnboarding = location == '/onboarding';
      final needsOnboarding = appState.userName.isEmpty;

      if (isRestore) return needsOnboarding ? '/onboarding' : '/';
      if (needsOnboarding && !isOnboarding) return '/onboarding';
      if (!needsOnboarding && isOnboarding) return '/';
      return null;
    },
    routes: [
      GoRoute(
        path: '/restore',
        builder: (context, state) => const RestoreScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) =>
            const OnboardingScreen(showProfileSetup: true),
      ),
      ShellRoute(
        builder: (context, state, child) {
          return AppShellScaffold(
            currentLocation: state.uri.toString(),
            child: child,
          );
        },
        routes: [
          GoRoute(
            path: '/',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: DashboardScreen()),
          ),
          GoRoute(
            path: '/routines',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: RoutinesScreen()),
          ),
          GoRoute(
            path: '/exercises',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: ExercisesScreen()),
          ),
          GoRoute(
            path: '/progress',
            pageBuilder: (context, state) =>
                const NoTransitionPage(child: ProgressScreen()),
          ),
          if (shouldShowTrainingEngineDebug())
            GoRoute(
              path: '/debug/training-engine',
              builder: (context, state) => const TrainingEngineDebugScreen(),
            ),
        ],
      ),
      GoRoute(
        path: '/routine/new',
        builder: (context, state) => const RoutineEditorScreen(),
      ),
      GoRoute(
        path: '/routine-groups',
        builder: (context, state) => const RoutineGroupsScreen(),
      ),
      GoRoute(
        path: '/routine-groups/new',
        builder: (context, state) => const RoutineGroupEditorScreen(),
      ),
      GoRoute(
        path: '/routine-groups/:groupId/edit',
        builder: (context, state) =>
            RoutineGroupEditorScreen(groupId: state.pathParameters['groupId']),
      ),
      GoRoute(
        path: '/routine/:routineId/edit',
        builder: (context, state) =>
            RoutineEditorScreen(routineId: state.pathParameters['routineId']),
      ),
      GoRoute(
        path: '/exercise/new',
        builder: (context, state) => const ExerciseEditorScreen(),
      ),
      GoRoute(
        path: '/exercise/:exerciseId/edit',
        builder: (context, state) => ExerciseEditorScreen(
          exerciseId: state.pathParameters['exerciseId'],
        ),
      ),
      GoRoute(
        path: '/workout/active',
        builder: (context, state) => const ActiveWorkoutScreen(),
      ),
      GoRoute(
        path: '/workout/:sessionId/summary',
        builder: (context, state) =>
            WorkoutSummaryScreen(sessionId: state.pathParameters['sessionId']!),
      ),
      GoRoute(
        path: '/routines/smart-planner',
        builder: (context, state) => const SmartPlannerScreen(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const SettingsScreen(),
      ),
    ],
  );
});
