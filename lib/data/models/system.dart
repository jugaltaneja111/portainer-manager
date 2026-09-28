import 'json_utils.dart';

class SystemStatus {
  const SystemStatus({required this.version, required this.instanceId});

  final String version;
  final String instanceId;

  factory SystemStatus.fromJson(Map<String, dynamic> json) => SystemStatus(
        version: asString(json['Version']),
        instanceId: asString(json['InstanceID']),
      );
}

class SystemVersion {
  const SystemVersion({
    required this.serverVersion,
    required this.edition,
    required this.updateAvailable,
    this.latestVersion,
    this.support,
    this.dockerVersion,
    this.composeVersion,
  });

  final String serverVersion;
  final String edition;
  final bool updateAvailable;
  final String? latestVersion;
  final String? support;
  final String? dockerVersion;
  final String? composeVersion;

  factory SystemVersion.fromJson(Map<String, dynamic> json) {
    final deps = asMap(json['Dependencies']);
    return SystemVersion(
      serverVersion: asString(json['ServerVersion']),
      edition: asString(json['ServerEdition'], 'CE'),
      updateAvailable: asBool(json['UpdateAvailable']),
      latestVersion: asTrimmedOrNull(json['LatestVersion']),
      support: asTrimmedOrNull(json['VersionSupport']),
      dockerVersion: asTrimmedOrNull(deps['DockerVersion']),
      composeVersion: asTrimmedOrNull(deps['ComposeVersion']),
    );
  }
}

/// Portainer user role: 1 = administrator, 2 = standard user.
class PortainerUser {
  const PortainerUser({
    required this.id,
    required this.username,
    required this.role,
  });

  final int id;
  final String username;
  final int role;

  bool get isAdmin => role == 1;

  String get roleLabel => isAdmin ? 'Administrator' : 'Standard user';

  factory PortainerUser.fromJson(Map<String, dynamic> json) => PortainerUser(
        id: asInt(json['Id']),
        username: asString(json['Username']),
        role: asInt(json['Role'], 2),
      );
}

class Team {
  const Team({required this.id, required this.name});

  final int id;
  final String name;

  factory Team.fromJson(Map<String, dynamic> json) =>
      Team(id: asInt(json['Id']), name: asString(json['Name']));
}

/// Role in a team: 1 = leader, 2 = member.
class TeamMembership {
  const TeamMembership({
    required this.id,
    required this.userId,
    required this.teamId,
    required this.role,
  });

  final int id;
  final int userId;
  final int teamId;
  final int role;

  bool get isLeader => role == 1;

  factory TeamMembership.fromJson(Map<String, dynamic> json) => TeamMembership(
        id: asInt(json['Id']),
        userId: asInt(json['UserID']),
        teamId: asInt(json['TeamID']),
        role: asInt(json['Role'], 2),
      );
}

class ApiKey {
  const ApiKey({
    required this.id,
    required this.description,
    required this.prefix,
    this.created,
    this.lastUsed,
  });

  final int id;
  final String description;
  final String prefix;
  final DateTime? created;
  final DateTime? lastUsed;

  factory ApiKey.fromJson(Map<String, dynamic> json) => ApiKey(
        id: asInt(json['id']),
        description: asString(json['description']),
        prefix: asString(json['prefix']),
        created: unixSeconds(json['dateCreated']),
        lastUsed: unixSeconds(json['lastUsed']),
      );
}

class Registry {
  const Registry({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    required this.authentication,
    required this.username,
  });

  final int id;
  final String name;

  /// 1 Quay, 2 Azure, 3 custom, 4 GitLab, 5 ProGet, 6 Docker Hub, 7 ECR, 8 GitHub.
  final int type;
  final String url;
  final bool authentication;
  final String username;

  String get typeLabel => switch (type) {
        1 => 'Quay.io',
        2 => 'Azure',
        3 => 'Custom',
        4 => 'GitLab',
        5 => 'ProGet',
        6 => 'Docker Hub',
        7 => 'AWS ECR',
        8 => 'GitHub',
        _ => 'Registry',
      };

  factory Registry.fromJson(Map<String, dynamic> json) => Registry(
        id: asInt(json['Id']),
        name: asString(json['Name']),
        type: asInt(json['Type'], 3),
        url: asString(json['URL']),
        authentication: asBool(json['Authentication']),
        username: asString(json['Username']),
      );
}

class Tag {
  const Tag({required this.id, required this.name});

  final int id;
  final String name;

  factory Tag.fromJson(Map<String, dynamic> json) =>
      Tag(id: asInt(json['ID'] ?? json['Id']), name: asString(json['Name']));
}

class EnvironmentGroup {
  const EnvironmentGroup({
    required this.id,
    required this.name,
    required this.description,
  });

  final int id;
  final String name;
  final String description;

  factory EnvironmentGroup.fromJson(Map<String, dynamic> json) =>
      EnvironmentGroup(
        id: asInt(json['Id']),
        name: asString(json['Name']),
        description: asString(json['Description']),
      );
}

/// Portainer stores several dates as Unix seconds; 0 means "never".
DateTime? unixSeconds(Object? value) {
  final seconds = asIntOrNull(value);
  if (seconds == null || seconds <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
}
