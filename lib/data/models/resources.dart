import 'container.dart';
import 'json_utils.dart';

class ImageSummary {
  const ImageSummary({
    required this.id,
    required this.repoTags,
    required this.repoDigests,
    required this.size,
    required this.created,
    required this.labels,
  });

  final String id;
  final List<String> repoTags;
  final List<String> repoDigests;
  final int size;
  final DateTime? created;
  final Map<String, String> labels;

  /// Tags other than the `<none>:<none>` placeholder.
  List<String> get tags =>
      repoTags.where((tag) => tag != '<none>:<none>').toList(growable: false);

  bool get isDangling => tags.isEmpty;

  String get displayName => tags.isEmpty ? '<untagged>' : tags.first;

  factory ImageSummary.fromJson(Map<String, dynamic> json) => ImageSummary(
        id: asString(json['Id']),
        repoTags: asStringList(json['RepoTags']),
        repoDigests: asStringList(json['RepoDigests']),
        size: asInt(json['Size']),
        created: unixToDate(json['Created']),
        labels: asStringMap(json['Labels']),
      );
}

/// `GET /images/{id}/json` plus `/history`, kept raw for the detail screen.
class ImageDetails {
  const ImageDetails(this.raw, this.history);

  final Map<String, dynamic> raw;
  final List<ImageLayer> history;

  Map<String, dynamic> get config => asMap(raw['Config']);

  String get id => asString(raw['Id']);
  List<String> get repoTags => asStringList(raw['RepoTags']);
  String get os => asString(raw['Os']);
  String get architecture => asString(raw['Architecture']);
  int get size => asInt(raw['Size']);
  DateTime? get created => asDate(raw['Created']);
  String get author => asString(raw['Author']);
  List<String> get env => asStringList(config['Env']);
  List<String> get cmd => asStringList(config['Cmd']);
  List<String> get entrypoint => asStringList(config['Entrypoint']);
  List<String> get exposedPorts => asMap(config['ExposedPorts']).keys.toList();
  List<String> get volumes => asMap(config['Volumes']).keys.toList();
  String get workingDir => asString(config['WorkingDir']);
  Map<String, String> get labels => asStringMap(config['Labels']);
}

class ImageLayer {
  const ImageLayer({
    required this.createdBy,
    required this.size,
    required this.created,
  });

  final String createdBy;
  final int size;
  final DateTime? created;

  factory ImageLayer.fromJson(Map<String, dynamic> json) => ImageLayer(
        createdBy: asString(json['CreatedBy']),
        size: asInt(json['Size']),
        created: unixToDate(json['Created']),
      );
}

class VolumeSummary {
  const VolumeSummary({
    required this.name,
    required this.driver,
    required this.mountpoint,
    required this.scope,
    required this.labels,
    required this.options,
    this.created,
  });

  final String name;
  final String driver;
  final String mountpoint;
  final String scope;
  final Map<String, String> labels;
  final Map<String, String> options;
  final DateTime? created;

  String? get composeProject => labels[kComposeProjectLabel];

  /// Docker generates 64-hex-char names for anonymous volumes.
  bool get isAnonymous => RegExp(r'^[0-9a-f]{64}$').hasMatch(name);

  factory VolumeSummary.fromJson(Map<String, dynamic> json) => VolumeSummary(
        name: asString(json['Name']),
        driver: asString(json['Driver']),
        mountpoint: asString(json['Mountpoint']),
        scope: asString(json['Scope']),
        labels: asStringMap(json['Labels']),
        options: asStringMap(json['Options']),
        created: asDate(json['CreatedAt']),
      );
}

class NetworkSummary {
  const NetworkSummary({
    required this.id,
    required this.name,
    required this.driver,
    required this.scope,
    required this.internal,
    required this.attachable,
    required this.subnets,
    required this.gateways,
    required this.labels,
    required this.containers,
    this.created,
  });

  final String id;
  final String name;
  final String driver;
  final String scope;
  final bool internal;
  final bool attachable;
  final List<String> subnets;
  final List<String> gateways;
  final Map<String, String> labels;

  /// Only filled by `GET /networks/{id}`: container id → name / IPv4.
  final List<NetworkEndpoint> containers;
  final DateTime? created;

  /// bridge, host and none come with Docker and cannot be removed.
  bool get isPredefined => name == 'bridge' || name == 'host' || name == 'none';

  String? get composeProject => labels[kComposeProjectLabel];

  factory NetworkSummary.fromJson(Map<String, dynamic> json) {
    final configs = asList(asMap(json['IPAM'])['Config']).map(asMap);
    final containers = <NetworkEndpoint>[];
    asMap(json['Containers']).forEach((id, value) {
      final map = asMap(value);
      containers.add(NetworkEndpoint(
        containerId: id,
        name: asString(map['Name']),
        ipv4: asString(map['IPv4Address']),
        macAddress: asString(map['MacAddress']),
      ));
    });
    return NetworkSummary(
      id: asString(json['Id']),
      name: asString(json['Name']),
      driver: asString(json['Driver']),
      scope: asString(json['Scope']),
      internal: asBool(json['Internal']),
      attachable: asBool(json['Attachable']),
      subnets: configs
          .map((config) => asString(config['Subnet']))
          .where((value) => value.isNotEmpty)
          .toList(growable: false),
      gateways: configs
          .map((config) => asString(config['Gateway']))
          .where((value) => value.isNotEmpty)
          .toList(growable: false),
      labels: asStringMap(json['Labels']),
      containers: containers,
      created: asDate(json['Created']),
    );
  }
}

class NetworkEndpoint {
  const NetworkEndpoint({
    required this.containerId,
    required this.name,
    required this.ipv4,
    required this.macAddress,
  });

  final String containerId;
  final String name;
  final String ipv4;
  final String macAddress;
}
