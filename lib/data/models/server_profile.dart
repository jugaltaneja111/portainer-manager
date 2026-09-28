import '../../core/http_client.dart';
import 'json_utils.dart';

class ServerProfile {
  const ServerProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.authMode = AuthMode.password,
    this.username = '',
    this.allowBadCertificate = false,
    this.lastConnectedAt,
    this.lastVersion,
  });

  final String id;
  final String name;
  final String baseUrl;
  final AuthMode authMode;

  /// Only used in password mode.
  final String username;
  final bool allowBadCertificate;
  final DateTime? lastConnectedAt;
  final String? lastVersion;

  String get host {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.isEmpty) return baseUrl;
    return uri.host;
  }

  int? get port {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasPort) return null;
    return uri.port;
  }

  bool get isHttps => baseUrl.startsWith('https://');

  String get subtitle {
    final buffer = StringBuffer(host);
    final value = port;
    if (value != null) buffer.write(':$value');
    if (authMode == AuthMode.token) {
      buffer.write(' · access token');
    } else if (username.isNotEmpty) {
      buffer.write(' · $username');
    }
    return buffer.toString();
  }

  ServerProfile copyWith({
    String? name,
    String? baseUrl,
    AuthMode? authMode,
    String? username,
    bool? allowBadCertificate,
    DateTime? lastConnectedAt,
    String? lastVersion,
  }) {
    return ServerProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      authMode: authMode ?? this.authMode,
      username: username ?? this.username,
      allowBadCertificate: allowBadCertificate ?? this.allowBadCertificate,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
      lastVersion: lastVersion ?? this.lastVersion,
    );
  }

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    return ServerProfile(
      id: asString(json['id']),
      name: asString(json['name']),
      baseUrl: asString(json['baseUrl']),
      authMode: json['authMode'] == AuthMode.token.name
          ? AuthMode.token
          : AuthMode.password,
      username: asString(json['username']),
      allowBadCertificate: asBool(json['allowBadCertificate']),
      lastConnectedAt: asDate(json['lastConnectedAt']),
      lastVersion: asStringOrNull(json['lastVersion']),
    );
  }

  Map<String, dynamic> toJson() => pruneNulls({
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'authMode': authMode.name,
        'username': username,
        'allowBadCertificate': allowBadCertificate,
        'lastConnectedAt': lastConnectedAt?.toIso8601String(),
        'lastVersion': lastVersion,
      });

  static String newId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);
}

class ConnectionCheckResult {
  const ConnectionCheckResult({
    required this.version,
    required this.edition,
    required this.username,
    required this.isAdmin,
    required this.environmentCount,
    this.responseTime,
  });

  final String version;
  final String edition;
  final String username;
  final bool isAdmin;
  final int environmentCount;
  final Duration? responseTime;
}
