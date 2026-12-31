import 'json_utils.dart';
import 'system.dart';

class EnvVar {
  const EnvVar(this.name, this.value);

  final String name;
  final String value;

  factory EnvVar.fromJson(Map<String, dynamic> json) =>
      EnvVar(asString(json['name']), asString(json['value']));

  Map<String, dynamic> toJson() => {'name': name, 'value': value};

  /// Parses `KEY=value` lines (a .env file). Blank lines and `#` comments are
  /// skipped; the value keeps everything after the first `=`.
  static List<EnvVar> parseLines(String text) {
    final result = <EnvVar>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final index = line.indexOf('=');
      if (index <= 0) {
        result.add(EnvVar(line, ''));
      } else {
        result.add(EnvVar(
          line.substring(0, index).trim(),
          line.substring(index + 1),
        ));
      }
    }
    return result;
  }

  static String toLines(List<EnvVar> vars) =>
      vars.map((item) => '${item.name}=${item.value}').join('\n');
}

class StackGitConfig {
  const StackGitConfig({
    required this.url,
    required this.referenceName,
    required this.configFilePath,
    required this.configHash,
    required this.hasAuthentication,
    this.username,
  });

  final String url;
  final String referenceName;
  final String configFilePath;
  final String configHash;
  final bool hasAuthentication;
  final String? username;

  factory StackGitConfig.fromJson(Map<String, dynamic> json) {
    final auth = json['Authentication'];
    return StackGitConfig(
      url: asString(json['URL']),
      referenceName: asString(json['ReferenceName']),
      configFilePath: asString(json['ConfigFilePath']),
      configHash: asString(json['ConfigHash']),
      hasAuthentication: auth is Map && auth.isNotEmpty,
      username: auth is Map ? asTrimmedOrNull(auth['Username']) : null,
    );
  }
}

class StackAutoUpdate {
  const StackAutoUpdate({
    required this.interval,
    required this.webhook,
    required this.forceUpdate,
    required this.forcePullImage,
  });

  final String interval;
  final String webhook;
  final bool forceUpdate;
  final bool forcePullImage;

  factory StackAutoUpdate.fromJson(Map<String, dynamic> json) =>
      StackAutoUpdate(
        interval: asString(json['Interval']),
        webhook: asString(json['Webhook']),
        forceUpdate: asBool(json['ForceUpdate']),
        forcePullImage: asBool(json['ForcePullImage']),
      );
}

/// A Portainer stack. Type 1 = Swarm, 2 = Compose, 3 = Kubernetes.
class PortainerStack {
  const PortainerStack({
    required this.id,
    required this.name,
    required this.type,
    required this.endpointId,
    required this.status,
    required this.env,
    required this.entryPoint,
    required this.deploying,
    this.lastError,
    this.gitConfig,
    this.autoUpdate,
    this.created,
    this.updated,
    this.createdBy,
    this.updatedBy,
    this.fromAppTemplate = false,
    this.prune = false,
  });

  final int id;
  final String name;
  final int type;
  final int endpointId;

  /// 1 active, 2 inactive, 3 deploying, 4 error.
  final int status;
  final List<EnvVar> env;
  final String entryPoint;

  /// The latest DeploymentStatus entry is 3 (deploying).
  final bool deploying;

  /// Message of the latest DeploymentStatus entry when it is an error.
  final String? lastError;
  final StackGitConfig? gitConfig;
  final StackAutoUpdate? autoUpdate;
  final DateTime? created;
  final DateTime? updated;
  final String? createdBy;
  final String? updatedBy;
  final bool fromAppTemplate;

  /// The saved "prune services" option. Every update stores the value it is
  /// sent, so this has to be passed along to keep it.
  final bool prune;

  bool get isActive => status == 1;

  bool get isError => status == 4;

  String get statusLabel => switch (status) {
        1 => 'Active',
        2 => 'Inactive',
        3 => 'Deploying',
        4 => 'Error',
        _ => 'Unknown',
      };

  bool get isGit => gitConfig != null && gitConfig!.url.isNotEmpty;

  bool get isCompose => type == 2;

  String? get webhookId {
    final id = autoUpdate?.webhook;
    return id == null || id.isEmpty ? null : id;
  }

  factory PortainerStack.fromJson(Map<String, dynamic> json) {
    final deployments = asList(json['DeploymentStatus']);
    final latest = deployments.isEmpty ? null : asMap(deployments.last);
    final git = json['GitConfig'];
    final autoUpdate = json['AutoUpdate'];
    return PortainerStack(
      id: asInt(json['Id']),
      name: asString(json['Name']),
      type: asInt(json['Type'], 2),
      endpointId: asInt(json['EndpointId']),
      status: asInt(json['Status'], 2),
      env: asList(json['Env'])
          .map((item) => EnvVar.fromJson(asMap(item)))
          .toList(growable: false),
      entryPoint: asString(json['EntryPoint'], 'docker-compose.yml'),
      deploying: asInt(json['Status']) == 3 || asInt(latest?['Status']) == 3,
      lastError: asInt(latest?['Status']) == 4
          ? asTrimmedOrNull(latest?['Message'])
          : null,
      gitConfig: git is Map ? StackGitConfig.fromJson(asMap(git)) : null,
      autoUpdate: autoUpdate is Map
          ? StackAutoUpdate.fromJson(asMap(autoUpdate))
          : null,
      created: unixSeconds(json['CreationDate']),
      updated: unixSeconds(json['UpdateDate']),
      createdBy: asTrimmedOrNull(json['CreatedBy']),
      updatedBy: asTrimmedOrNull(json['UpdatedBy']),
      fromAppTemplate: asBool(json['FromAppTemplate']),
      prune: asBool(asMap(json['Option'])['Prune']),
    );
  }
}
