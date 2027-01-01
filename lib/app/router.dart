import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/models/models.dart';
import '../features/common/json_view_screen.dart';
import '../features/containers/console_screen.dart';
import '../features/containers/container_create_screen.dart';
import '../features/containers/container_detail_screen.dart';
import '../features/containers/containers_screen.dart';
import '../features/containers/inspect_route.dart';
import '../features/containers/logs_screen.dart';
import '../features/containers/stats_screen.dart';
import '../features/admin/account_screen.dart';
import '../features/admin/portainer_settings_screen.dart';
import '../features/admin/registries_screen.dart';
import '../features/admin/users_screen.dart';
import '../features/dashboard/dashboard_screen.dart';
import '../features/events/events_screen.dart';
import '../features/images/image_detail_screen.dart';
import '../features/images/images_screen.dart';
import '../features/images/pull_image_screen.dart';
import '../features/networks/networks_screen.dart';
import '../features/stacks/stack_detail_screen.dart';
import '../features/stacks/stack_editor_screen.dart';
import '../features/stacks/stacks_screen.dart';
import '../features/templates/templates_screen.dart';
import '../features/volumes/volumes_screen.dart';
import '../features/environments/environments_screen.dart';
import '../features/health/health_screen.dart';
import '../features/health/health_watcher.dart';
import '../features/profiles/profile_edit_screen.dart';
import '../features/profiles/profiles_screen.dart';
import '../features/settings/about_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/updates/updates_screen.dart';
import 'more_screen.dart';
import 'providers.dart';
import 'shell.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

GoRoute _route(String path, Widget Function(GoRouterState state) build) =>
    GoRoute(path: path, builder: (context, state) => build(state));

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/',
    redirect: (context, state) {
      final profiles = ref.read(profilesProvider);
      // With no server saved, only the profile list and form are reachable.
      if (profiles.isEmpty && !state.matchedLocation.startsWith('/profiles')) {
        return '/profiles';
      }
      return null;
    },
    routes: [
      ShellRoute(
        builder: (context, state, child) => HealthWatcher(
          child: UpdateWatcher(
            child: AppShell(location: state.matchedLocation, child: child),
          ),
        ),
        routes: [
          _route('/', (_) => const DashboardScreen()),
          _route(
              '/containers',
              (state) => ContainersScreen(
                  initialFilter: state.uri.queryParameters['filter'])),
          _route('/stacks', (_) => const StacksScreen()),
          _route('/images', (_) => const ImagesScreen()),
          _route('/more', (_) => const MoreScreen()),
        ],
      ),
      _route('/profiles', (_) => const ProfilesScreen()),
      _route(
        '/profiles/new',
        (_) => const ProfileEditScreen(),
      ),
      // The id, not the profile object, goes in the route: `extra` objects
      // don't survive a router refresh (they come back as JSON maps).
      _route(
        '/profiles/:id/edit',
        (state) => ProfileEditScreen(
          profile: ref
              .read(profilesProvider)
              .where((p) => p.id == state.pathParameters['id'])
              .firstOrNull,
        ),
      ),
      _route('/environments', (_) => const EnvironmentsScreen()),
      _route(
        '/containers/new',
        (state) => ContainerCreateScreen(
          source: state.extra is ContainerDetails
              ? state.extra as ContainerDetails
              : null,
          template:
              state.extra is AppTemplate ? state.extra as AppTemplate : null,
        ),
      ),
      _route(
        '/containers/:id',
        (state) => ContainerDetailScreen(id: state.pathParameters['id']!),
      ),
      _route(
        '/containers/:id/logs',
        (state) => LogsScreen(id: state.pathParameters['id']!),
      ),
      _route(
        '/containers/:id/stats',
        (state) => StatsScreen(id: state.pathParameters['id']!),
      ),
      _route(
        '/containers/:id/console',
        (state) => ConsoleScreen(id: state.pathParameters['id']!),
      ),
      _route(
        '/containers/:id/inspect',
        (state) => ContainerInspectRoute(id: state.pathParameters['id']!),
      ),
      _route(
        '/json',
        (state) {
          final (title, json) = state.extra as (String, Object?);
          return JsonViewScreen(title: title, json: json);
        },
      ),
      _route(
        '/stacks/new',
        (state) => StackEditorScreen(draft: state.extra as StackDraft?),
      ),
      _route(
        '/stacks/external/:name',
        (state) => ExternalStackScreen(name: state.pathParameters['name']!),
      ),
      _route(
        '/stacks/:id',
        (state) =>
            StackDetailScreen(id: int.parse(state.pathParameters['id']!)),
      ),
      _route(
        '/stacks/:id/edit',
        (state) =>
            StackEditorScreen(stackId: int.parse(state.pathParameters['id']!)),
      ),
      _route(
        '/images/pull',
        (state) => PullImageScreen(initial: state.extra as String?),
      ),
      _route(
        '/images/:id',
        (state) => ImageDetailScreen(id: state.pathParameters['id']!),
      ),
      _route('/volumes', (_) => const VolumesScreen()),
      _route(
        '/volumes/:name',
        (state) => VolumeDetailScreen(name: state.pathParameters['name']!),
      ),
      _route('/networks', (_) => const NetworksScreen()),
      _route(
        '/networks/:id',
        (state) => NetworkDetailScreen(id: state.pathParameters['id']!),
      ),
      _route('/templates', (_) => const TemplatesScreen()),
      _route('/events', (_) => const EventsScreen()),
      _route('/registries', (_) => const RegistriesScreen()),
      _route('/account', (_) => const AccountScreen()),
      _route('/users', (_) => const UsersScreen()),
      _route('/portainer-settings', (_) => const PortainerSettingsScreen()),
      _route('/backup', (_) => const BackupScreen()),
      _route('/updates', (_) => const UpdatesScreen()),
      _route('/health', (_) => const HealthScreen()),
      _route('/settings', (_) => const SettingsScreen()),
      _route('/about', (_) => const AboutScreen()),
    ],
  );
  // The redirect only depends on whether any server is saved. Refreshing on
  // every profile change (e.g. "last connected" after a test) would rebuild
  // the page stack and break screens that received an `extra` object.
  ref.listen(profilesProvider, (previous, next) {
    if ((previous?.isEmpty ?? true) != next.isEmpty) router.refresh();
  });
  return router;
});
