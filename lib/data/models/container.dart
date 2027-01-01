import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import 'json_utils.dart';

const String kComposeProjectLabel = 'com.docker.compose.project';
const String kComposeServiceLabel = 'com.docker.compose.service';

class PortMapping {
  const PortMapping({
    required this.privatePort,
    required this.type,
    this.publicPort,
    this.ip,
  });

  final int privatePort;
  final int? publicPort;
  final String type;
  final String? ip;

  String get label => publicPort == null
      ? '$privatePort/$type'
      : '$publicPort:$privatePort/$type';

  factory PortMapping.fromJson(Map<String, dynamic> json) => PortMapping(
        privatePort: asInt(json['PrivatePort']),
        publicPort: asIntOrNull(json['PublicPort']),
        type: asString(json['Type'], 'tcp'),
        ip: asTrimmedOrNull(json['IP']),
      );
}

/// Docker's `GET /containers/json` item.
class ContainerSummary {
  const ContainerSummary({
    required this.id,
    required this.names,
    required this.image,
    required this.imageId,
    required this.command,
    required this.created,
    required this.state,
    required this.status,
    required this.ports,
    required this.labels,
    required this.networks,
    required this.mountNames,
    this.networkMode = '',
  });

  final String id;
  final List<String> names;
  final String image;
  final String imageId;
  final String command;
  final DateTime? created;

  /// created, running, paused, restarting, removing, exited, dead
  final String state;

  /// Human text, e.g. "Up 3 hours (healthy)".
  final String status;
  final List<PortMapping> ports;
  final Map<String, String> labels;
  final List<String> networks;

  /// Volume names (named volumes only) and bind sources.
  final List<String> mountNames;

  /// `bridge`, `host`, a network's name, or `container:<id>` when it shares
  /// another container's network.
  final String networkMode;

  String get name => containerName(names, fallback: shortId(id));

  String? get composeProject => labels[kComposeProjectLabel];

  String? get composeService => labels[kComposeServiceLabel];

  bool get isRunning => state == 'running';

  bool get isPaused => state == 'paused';

  /// healthy / unhealthy / starting, or null without a health check.
  String? get health {
    final match =
        RegExp(r'\((healthy|unhealthy|health: starting)\)').firstMatch(status);
    if (match == null) return null;
    final value = match.group(1)!;
    return value == 'health: starting' ? 'starting' : value;
  }

  bool get isPortainer =>
      image.startsWith('portainer/portainer') ||
      image.startsWith('portainer/agent') ||
      labels['io.portainer.server'] == 'true';

  List<PortMapping> get publishedPorts {
    final seen = <String>{};
    return ports
        .where((port) => port.publicPort != null)
        .where((port) => seen.add('${port.publicPort}/${port.type}'))
        .toList(growable: false);
  }

  factory ContainerSummary.fromJson(Map<String, dynamic> json) {
    final networks = asMap(asMap(json['NetworkSettings'])['Networks']);
    return ContainerSummary(
      id: asString(json['Id']),
      names: asStringList(json['Names']),
      image: asString(json['Image']),
      imageId: asString(json['ImageID']),
      command: asString(json['Command']),
      created: unixToDate(json['Created']),
      state: asString(json['State']),
      status: asString(json['Status']),
      ports: asList(json['Ports'])
          .map((item) => PortMapping.fromJson(asMap(item)))
          .toList(growable: false),
      labels: asStringMap(json['Labels']),
      networks: networks.keys.toList(growable: false),
      mountNames: asList(json['Mounts'])
          .map((item) {
            final mount = asMap(item);
            return asString(mount['Name'], asString(mount['Source']));
          })
          .where((name) => name.isNotEmpty)
          .toList(growable: false),
      networkMode: asString(asMap(json['HostConfig'])['NetworkMode']),
    );
  }
}

/// The containers that use [host]'s network (a VPN container's clients, for
/// example). They lose it for good when [host] is replaced.
List<ContainerSummary> networkGuests(
  ContainerSummary host,
  List<ContainerSummary> all,
) =>
    all
        .where((c) =>
            c.networkMode == 'container:${host.id}' ||
            c.networkMode == 'container:${host.name}')
        .toList(growable: false);

StateTone stateTone(String state, {String? health}) {
  if (health == 'unhealthy') return StateTone.bad;
  return switch (state) {
    'running' => health == 'starting' ? StateTone.warn : StateTone.good,
    'paused' || 'restarting' || 'removing' => StateTone.warn,
    'dead' => StateTone.bad,
    _ => StateTone.idle,
  };
}

class MountInfo {
  const MountInfo({
    required this.type,
    required this.source,
    required this.destination,
    required this.readWrite,
    this.name,
  });

  final String type;
  final String? name;
  final String source;
  final String destination;
  final bool readWrite;

  factory MountInfo.fromJson(Map<String, dynamic> json) => MountInfo(
        type: asString(json['Type']),
        name: asTrimmedOrNull(json['Name']),
        source: asString(json['Source']),
        destination: asString(json['Destination']),
        readWrite: asBool(json['RW'], true),
      );
}

class ContainerNetwork {
  const ContainerNetwork({
    required this.name,
    required this.networkId,
    required this.ipAddress,
    required this.gateway,
    required this.macAddress,
    required this.aliases,
  });

  final String name;
  final String networkId;
  final String ipAddress;
  final String gateway;
  final String macAddress;
  final List<String> aliases;
}

/// Docker's `GET /containers/{id}/json`. Typed getters over the raw map, so
/// the inspect view and "duplicate" keep every field.
class ContainerDetails {
  const ContainerDetails(this.raw);

  final Map<String, dynamic> raw;

  Map<String, dynamic> get _config => asMap(raw['Config']);
  Map<String, dynamic> get _state => asMap(raw['State']);
  Map<String, dynamic> get hostConfig => asMap(raw['HostConfig']);
  Map<String, dynamic> get _networkSettings => asMap(raw['NetworkSettings']);

  Map<String, dynamic> get config => _config;

  String get id => asString(raw['Id']);

  String get name {
    final value = asString(raw['Name']);
    return value.startsWith('/') ? value.substring(1) : value;
  }

  String get image => asString(_config['Image']);

  String get imageId => asString(raw['Image']);

  DateTime? get created => asDate(raw['Created']);

  String get state => asString(_state['Status']);

  bool get running => asBool(_state['Running']);

  bool get paused => asBool(_state['Paused']);

  bool get restarting => asBool(_state['Restarting']);

  int get exitCode => asInt(_state['ExitCode']);

  int get restartCount => asInt(raw['RestartCount']);

  String? get error => asTrimmedOrNull(_state['Error']);

  bool get oomKilled => asBool(_state['OOMKilled']);

  int get pid => asInt(_state['Pid']);

  DateTime? get startedAt => _dockerDate(_state['StartedAt']);

  DateTime? get finishedAt => _dockerDate(_state['FinishedAt']);

  String? get health {
    final health = asMap(_state['Health']);
    return asTrimmedOrNull(health['Status']);
  }

  List<HealthLog> get healthLog => asList(asMap(_state['Health'])['Log'])
      .map((item) => HealthLog.fromJson(asMap(item)))
      .toList(growable: false);

  bool get tty => asBool(_config['Tty']);

  bool get openStdin => asBool(_config['OpenStdin']);

  List<String> get env => asStringList(_config['Env']);

  List<String> get cmd => asStringList(_config['Cmd']);

  List<String> get entrypoint => asStringList(_config['Entrypoint']);

  String get workingDir => asString(_config['WorkingDir']);

  String get user => asString(_config['User']);

  String get hostname => asString(_config['Hostname']);

  Map<String, String> get labels => asStringMap(_config['Labels']);

  String? get composeProject => labels[kComposeProjectLabel];

  String get restartPolicy {
    final policy = asMap(hostConfig['RestartPolicy']);
    final name = asString(policy['Name'], 'no');
    if (name == 'on-failure') {
      final retries = asInt(policy['MaximumRetryCount']);
      return retries > 0 ? 'on-failure:$retries' : 'on-failure';
    }
    return name.isEmpty ? 'no' : name;
  }

  bool get privileged => asBool(hostConfig['Privileged']);

  String get networkMode => asString(hostConfig['NetworkMode']);

  int get memoryLimit => asInt(hostConfig['Memory']);

  int get nanoCpus => asInt(hostConfig['NanoCpus']);

  List<MountInfo> get mounts => asList(raw['Mounts'])
      .map((item) => MountInfo.fromJson(asMap(item)))
      .toList(growable: false);

  List<ContainerNetwork> get networks {
    final networks = asMap(_networkSettings['Networks']);
    return networks.entries.map((entry) {
      final value = asMap(entry.value);
      return ContainerNetwork(
        name: entry.key,
        networkId: asString(value['NetworkID']),
        ipAddress: asString(value['IPAddress']),
        gateway: asString(value['Gateway']),
        macAddress: asString(value['MacAddress']),
        aliases: asStringList(value['Aliases']),
      );
    }).toList(growable: false);
  }

  /// "8080/tcp" → ["0.0.0.0:8080", "[::]:8080"], from the live bindings.
  Map<String, List<String>> get portBindings {
    final result = <String, List<String>>{};
    asMap(_networkSettings['Ports']).forEach((containerPort, value) {
      result[containerPort] = asList(value).map((binding) {
        final map = asMap(binding);
        final ip = asString(map['HostIp']);
        final port = asString(map['HostPort']);
        return ip.isEmpty
            ? port
            : (ip.contains(':') ? '[$ip]:$port' : '$ip:$port');
      }).toList(growable: false);
    });
    return result;
  }

  bool get isPortainer =>
      image.startsWith('portainer/portainer') ||
      image.startsWith('portainer/agent');

  static DateTime? _dockerDate(Object? value) {
    final date = asDate(value);
    // Docker uses 0001-01-01T00:00:00Z for "never".
    if (date == null || date.toUtc().year < 1970) return null;
    return date;
  }
}

class HealthLog {
  const HealthLog({
    required this.start,
    required this.exitCode,
    required this.output,
  });

  final DateTime? start;
  final int exitCode;
  final String output;

  factory HealthLog.fromJson(Map<String, dynamic> json) => HealthLog(
        start: asDate(json['Start']),
        exitCode: asInt(json['ExitCode']),
        output: asString(json['Output']).trim(),
      );
}

/// Docker list endpoints use Unix seconds for `Created`.
DateTime? unixToDate(Object? value) {
  final seconds = asIntOrNull(value);
  if (seconds == null || seconds <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
}
