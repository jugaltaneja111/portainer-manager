import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/access_token.dart';
import '../../core/http_client.dart';
import '../../core/secure_store.dart';
import '../api/portainer_api.dart';
import '../models/models.dart';

class ProfileRepository {
  ProfileRepository({
    required SecureStore secureStore,
    required SharedPreferences preferences,
  })  : _secureStore = secureStore,
        _preferences = preferences;

  final SecureStore _secureStore;
  final SharedPreferences _preferences;

  static const String _profilesKey = 'profiles.v1';

  /// The password (password mode) or the access token (token mode).
  static String secretKey(String id) => 'srv_${id}_secret';

  List<ServerProfile> loadAll() {
    final raw = _preferences.getString(_profilesKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      return asList(decoded)
          .map((element) => ServerProfile.fromJson(asMap(element)))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveAll(List<ServerProfile> profiles) async {
    final encoded = jsonEncode(
      profiles.map((profile) => profile.toJson()).toList(growable: false),
    );
    await _preferences.setString(_profilesKey, encoded);
  }

  Future<String?> secretFor(String id) => _secureStore.read(secretKey(id));

  Future<void> saveSecret(String id, String secret) =>
      _secureStore.write(secretKey(id), secret);

  Future<void> deleteSecret(String id) => _secureStore.delete(secretKey(id));

  /// The server's Cloudflare Access service token, as one value.
  static String accessKey(String id) => 'srv_${id}_cf_access';

  Future<AccessServiceToken?> accessFor(String id) async =>
      AccessServiceToken.decode(await _secureStore.read(accessKey(id)));

  /// Null removes the token.
  Future<void> saveAccess(String id, AccessServiceToken? access) =>
      access == null
          ? _secureStore.delete(accessKey(id))
          : _secureStore.write(accessKey(id), access.encode());

  PortainerSession sessionFor(
    ServerProfile profile,
    String secret, {
    AccessServiceToken? access,
  }) =>
      PortainerSession(
        baseUrl: profile.baseUrl,
        mode: profile.authMode,
        username: profile.username,
        secret: secret,
        allowBadCertificate: profile.allowBadCertificate,
        access: access,
      );

  /// Checks the address is a Portainer, then that the login works.
  Future<ConnectionCheckResult> testConnection(
    ServerProfile profile, {
    required String secret,
    AccessServiceToken? access,
  }) async {
    final stopwatch = Stopwatch()..start();
    final session = sessionFor(profile, secret, access: access);
    final dio = createDio(session, receiveTimeout: const Duration(seconds: 15));
    try {
      final api = PortainerApi(dio);
      final status = await api.status();
      final me = await api.me();
      final version = await api.version();
      final environments = await api.environments();
      stopwatch.stop();
      return ConnectionCheckResult(
        version: status.version,
        edition: version.edition,
        username: me.username,
        isAdmin: me.isAdmin,
        environmentCount: environments.length,
        responseTime: stopwatch.elapsed,
      );
    } finally {
      dio.close(force: true);
      session.close();
    }
  }
}
