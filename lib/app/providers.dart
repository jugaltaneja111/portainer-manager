import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/access_token.dart';
import '../core/errors.dart';
import '../core/http_client.dart';
import '../core/secure_store.dart';
import '../core/settings.dart';
import '../data/api/docker_api.dart';
import '../data/api/portainer_api.dart';
import '../data/models/models.dart';
import '../data/repositories/profile_repository.dart';

final secureStoreProvider =
    Provider<SecureStore>((ref) => FlutterSecureStore());

final settingsStoreProvider = Provider<SettingsStore>(
  (ref) =>
      throw StateError('settingsStoreProvider must be overridden in main()'),
);

final initialProfilesProvider = Provider<List<ServerProfile>>(
  (ref) => const [],
);

final settingsProvider =
    StateNotifierProvider<SettingsController, AppSettings>((ref) {
  return SettingsController(ref.watch(settingsStoreProvider));
});

final profileRepositoryProvider = Provider<ProfileRepository>((ref) {
  return ProfileRepository(
    secureStore: ref.watch(secureStoreProvider),
    preferences: ref.watch(settingsStoreProvider).preferences,
  );
});

class ProfilesController extends StateNotifier<List<ServerProfile>> {
  ProfilesController(this._repository, List<ServerProfile> initial)
      : super(initial);

  final ProfileRepository _repository;

  Future<void> _persist(List<ServerProfile> profiles) async {
    state = profiles;
    await _repository.saveAll(profiles);
  }

  Future<void> add(
    ServerProfile profile,
    String secret, {
    AccessServiceToken? access,
  }) async {
    await _repository.saveSecret(profile.id, secret);
    if (access != null) await _repository.saveAccess(profile.id, access);
    await _persist([...state, profile]);
  }

  /// [secret] null keeps the stored one. The Cloudflare Access token has its
  /// own [setAccess].
  Future<void> update(ServerProfile profile, {String? secret}) async {
    if (secret != null) {
      await _repository.saveSecret(profile.id, secret);
    }
    await _persist(
      state
          .map((item) => item.id == profile.id ? profile : item)
          .toList(growable: false),
    );
  }

  Future<void> remove(String id) async {
    await _repository.deleteSecret(id);
    await _repository.saveAccess(id, null);
    await _persist(
      state.where((item) => item.id != id).toList(growable: false),
    );
  }

  Future<void> markConnected(String id, String version) async {
    final now = DateTime.now();
    await _persist(
      state
          .map(
            (item) => item.id == id
                ? item.copyWith(lastConnectedAt: now, lastVersion: version)
                : item,
          )
          .toList(growable: false),
    );
  }

  Future<String?> secretFor(String id) => _repository.secretFor(id);

  Future<AccessServiceToken?> accessFor(String id) => _repository.accessFor(id);

  /// Null removes the token.
  Future<void> setAccess(String id, AccessServiceToken? access) =>
      _repository.saveAccess(id, access);

  Future<ConnectionCheckResult> test(
    ServerProfile profile, {
    required String secret,
    AccessServiceToken? access,
  }) {
    return _repository.testConnection(profile, secret: secret, access: access);
  }
}

final profilesProvider =
    StateNotifierProvider<ProfilesController, List<ServerProfile>>((ref) {
  return ProfilesController(
    ref.watch(profileRepositoryProvider),
    ref.watch(initialProfilesProvider),
  );
});

final activeProfileProvider = Provider<ServerProfile?>((ref) {
  final profiles = ref.watch(profilesProvider);
  if (profiles.isEmpty) return null;
  final activeId = ref.watch(settingsProvider.select((s) => s.activeProfileId));
  for (final profile in profiles) {
    if (profile.id == activeId) return profile;
  }
  return profiles.first;
});

class ActiveConnection {
  ActiveConnection({
    required this.profile,
    required this.session,
    required this.dio,
    required this.api,
  });

  final ServerProfile profile;
  final PortainerSession session;
  final Dio dio;
  final PortainerApi api;
}

final activeConnectionProvider = FutureProvider<ActiveConnection?>((ref) async {
  final profile = ref.watch(activeProfileProvider);
  if (profile == null) return null;
  final repository = ref.watch(profileRepositoryProvider);
  final secret = await repository.secretFor(profile.id);
  if (secret == null) return null;
  final session = repository.sessionFor(
    profile,
    secret,
    access: await repository.accessFor(profile.id),
  );
  final dio = createDio(session);
  ref.onDispose(() {
    dio.close(force: true);
    session.close();
  });
  return ActiveConnection(
    profile: profile,
    session: session,
    dio: dio,
    api: PortainerApi(dio),
  );
});

Future<ActiveConnection> requireConnection(Ref ref) async {
  final connection = await ref.watch(activeConnectionProvider.future);
  if (connection == null) throw AppError.noServerSelected();
  return connection;
}

/// Server-wide data (not tied to an environment).
FutureProvider<T> serverData<T>(
  FutureOr<T> Function(Ref ref, PortainerApi api) fetch,
) {
  return FutureProvider<T>((ref) async {
    final connection = await requireConnection(ref);
    return fetch(ref, connection.api);
  });
}

final meProvider = serverData((ref, api) => api.me());

final systemVersionProvider = serverData((ref, api) => api.version());

final isAdminProvider = Provider<bool>(
  (ref) => ref.watch(meProvider).value?.isAdmin ?? false,
);

final environmentsProvider = serverData((ref, api) => api.environments());

/// The environment the Docker screens work on: the remembered one for this
/// server if it still exists and is supported, else the first supported one.
final activeEnvironmentProvider = FutureProvider<Environment?>((ref) async {
  final profile = ref.watch(activeProfileProvider);
  if (profile == null) return null;
  final environments = await ref.watch(environmentsProvider.future);
  final supported =
      environments.where((env) => env.isSupported).toList(growable: false);
  final rememberedId = ref.watch(
    settingsProvider.select((s) => s.environmentFor(profile.id)),
  );
  for (final env in supported) {
    if (env.id == rememberedId) return env;
  }
  return supported.isEmpty ? null : supported.first;
});

class EnvironmentScope {
  const EnvironmentScope({
    required this.environment,
    required this.docker,
    required this.api,
  });

  final Environment environment;
  final DockerApi docker;
  final PortainerApi api;

  int get id => environment.id;
}

Future<EnvironmentScope> requireEnvironment(Ref ref) async {
  final connection = await requireConnection(ref);
  final environment = await ref.watch(activeEnvironmentProvider.future);
  if (environment == null) throw AppError.noEnvironment();
  return EnvironmentScope(
    environment: environment,
    docker: connection.api.docker(environment.id),
    api: connection.api,
  );
}

/// Data from the active environment's Docker engine.
FutureProvider<T> envData<T>(
  FutureOr<T> Function(Ref ref, EnvironmentScope env) fetch,
) {
  return FutureProvider<T>((ref) async {
    final env = await requireEnvironment(ref);
    return fetch(ref, env);
  });
}

/// [requireEnvironment] for screens and actions, which hold a WidgetRef.
Future<EnvironmentScope> requireEnvironmentFor(WidgetRef ref) async {
  final connection = await ref.read(activeConnectionProvider.future);
  if (connection == null) throw AppError.noServerSelected();
  final environment = await ref.read(activeEnvironmentProvider.future);
  if (environment == null) throw AppError.noEnvironment();
  return EnvironmentScope(
    environment: environment,
    docker: connection.api.docker(environment.id),
    api: connection.api,
  );
}
