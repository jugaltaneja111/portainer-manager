import 'json_utils.dart';
import 'system.dart';

/// A Portainer environment (endpoint).
class Environment {
  const Environment({
    required this.id,
    required this.name,
    required this.type,
    required this.url,
    required this.status,
    required this.groupId,
    required this.tagIds,
    this.snapshot,
    this.publicUrl,
  });

  final int id;
  final String name;

  /// 1 Docker, 2 agent, 3 Azure ACI, 4 Edge agent (Docker), 5 local
  /// Kubernetes, 6 Kubernetes agent, 7 Edge agent (Kubernetes).
  final int type;
  final String url;

  /// 1 up, 2 down.
  final int status;
  final int groupId;
  final List<int> tagIds;
  final DockerSnapshot? snapshot;
  final String? publicUrl;

  bool get isUp => status == 1;

  bool get isDocker => type == 1 || type == 2 || type == 4;

  bool get isKubernetes => type == 5 || type == 6 || type == 7;

  bool get isSwarm => snapshot?.swarm ?? false;

  /// This app manages standalone Docker environments only.
  bool get isSupported => isDocker && !isSwarm;

  /// Portainer talks to this Docker over its own machine's socket. Only then
  /// may a single Docker call of Portainer's, such as an image pull, take
  /// longer than 60 seconds.
  bool get isLocalSocket =>
      type == 1 && (url.startsWith('unix://') || url.startsWith('npipe://'));

  String get typeLabel => switch (type) {
        1 => isLocalSocket ? 'Docker (local socket)' : 'Docker API',
        2 => 'Docker agent',
        3 => 'Azure ACI',
        4 => 'Edge agent',
        5 || 6 || 7 => 'Kubernetes',
        _ => 'Unknown',
      };

  String? get unsupportedReason {
    if (isKubernetes) return 'Kubernetes environments are not supported.';
    if (!isDocker) return '$typeLabel environments are not supported.';
    if (isSwarm) return 'Swarm environments are not supported yet.';
    return null;
  }

  factory Environment.fromJson(Map<String, dynamic> json) {
    final snapshots = asList(json['Snapshots']);
    return Environment(
      id: asInt(json['Id']),
      name: asString(json['Name']),
      type: asInt(json['Type']),
      url: asString(json['URL']),
      status: asInt(json['Status'], 2),
      groupId: asInt(json['GroupId'], 1),
      tagIds: asList(json['TagIds']).map(asInt).toList(growable: false),
      snapshot: snapshots.isEmpty
          ? null
          : DockerSnapshot.fromJson(asMap(snapshots.first)),
      publicUrl: asTrimmedOrNull(json['PublicURL']),
    );
  }
}

class DockerSnapshot {
  const DockerSnapshot({
    required this.time,
    required this.dockerVersion,
    required this.swarm,
    required this.running,
    required this.stopped,
    required this.healthy,
    required this.unhealthy,
    required this.images,
    required this.volumes,
    required this.stacks,
    required this.totalCpu,
    required this.totalMemory,
  });

  final DateTime? time;
  final String dockerVersion;
  final bool swarm;
  final int running;
  final int stopped;
  final int healthy;
  final int unhealthy;
  final int images;
  final int volumes;
  final int stacks;
  final int totalCpu;
  final int totalMemory;

  factory DockerSnapshot.fromJson(Map<String, dynamic> json) => DockerSnapshot(
        time: unixSeconds(json['Time']),
        dockerVersion: asString(json['DockerVersion']),
        swarm: asBool(json['Swarm']),
        running: asInt(json['RunningContainerCount']),
        stopped: asInt(json['StoppedContainerCount']),
        healthy: asInt(json['HealthyContainerCount']),
        unhealthy: asInt(json['UnhealthyContainerCount']),
        images: asInt(json['ImageCount']),
        volumes: asInt(json['VolumeCount']),
        stacks: asInt(json['StackCount']),
        totalCpu: asInt(json['TotalCPU']),
        totalMemory: asInt(json['TotalMemory']),
      );
}

/// `GET /api/docker/{envId}/dashboard`: live counts.
class DockerDashboard {
  const DockerDashboard({
    required this.running,
    required this.stopped,
    required this.healthy,
    required this.unhealthy,
    required this.totalContainers,
    required this.images,
    required this.imagesSize,
    required this.volumes,
    required this.networks,
    required this.stacks,
  });

  final int running;
  final int stopped;
  final int healthy;
  final int unhealthy;
  final int totalContainers;
  final int images;
  final int imagesSize;
  final int volumes;
  final int networks;
  final int stacks;

  factory DockerDashboard.fromJson(Map<String, dynamic> json) {
    final containers = asMap(json['containers']);
    final images = asMap(json['images']);
    return DockerDashboard(
      running: asInt(containers['running']),
      stopped: asInt(containers['stopped']),
      healthy: asInt(containers['healthy']),
      unhealthy: asInt(containers['unhealthy']),
      totalContainers: asInt(containers['total']),
      images: asInt(images['total']),
      imagesSize: asInt(images['size']),
      volumes: asInt(json['volumes']),
      networks: asInt(json['networks']),
      stacks: asInt(json['stacks']),
    );
  }
}

/// The parts of Docker's `GET /info` the dashboard shows.
class DockerInfo {
  const DockerInfo({
    required this.name,
    required this.serverVersion,
    required this.operatingSystem,
    required this.osType,
    required this.architecture,
    required this.kernelVersion,
    required this.cpus,
    required this.memory,
    required this.storageDriver,
    required this.loggingDriver,
    required this.dockerRootDir,
    required this.swarmActive,
  });

  final String name;
  final String serverVersion;
  final String operatingSystem;
  final String osType;
  final String architecture;
  final String kernelVersion;
  final int cpus;
  final int memory;
  final String storageDriver;
  final String loggingDriver;
  final String dockerRootDir;
  final bool swarmActive;

  factory DockerInfo.fromJson(Map<String, dynamic> json) {
    final swarm = asMap(json['Swarm']);
    return DockerInfo(
      name: asString(json['Name']),
      serverVersion: asString(json['ServerVersion']),
      operatingSystem: asString(json['OperatingSystem']),
      osType: asString(json['OSType']),
      architecture: asString(json['Architecture']),
      kernelVersion: asString(json['KernelVersion']),
      cpus: asInt(json['NCPU']),
      memory: asInt(json['MemTotal']),
      storageDriver: asString(json['Driver']),
      loggingDriver: asString(json['LoggingDriver']),
      dockerRootDir: asString(json['DockerRootDir']),
      swarmActive: asString(swarm['LocalNodeState']) == 'active',
    );
  }
}

/// `GET /system/df`: disk usage by type.
class DiskUsage {
  const DiskUsage({
    required this.imagesSize,
    required this.imagesReclaimable,
    required this.containersSize,
    required this.volumesSize,
    required this.buildCacheSize,
  });

  final int imagesSize;
  final int imagesReclaimable;
  final int containersSize;
  final int volumesSize;
  final int buildCacheSize;

  int get total => imagesSize + containersSize + volumesSize + buildCacheSize;

  factory DiskUsage.fromJson(Map<String, dynamic> json) {
    var imagesSize = 0;
    var reclaimable = 0;
    for (final raw in asList(json['Images'])) {
      final image = asMap(raw);
      final size = asInt(image['Size']);
      imagesSize += size;
      if (asInt(image['Containers']) == 0) reclaimable += size;
    }
    var containersSize = 0;
    for (final raw in asList(json['Containers'])) {
      containersSize += asInt(asMap(raw)['SizeRw']);
    }
    var volumesSize = 0;
    for (final raw in asList(json['Volumes'])) {
      final usage = asMap(asMap(raw)['UsageData']);
      final size = asInt(usage['Size']);
      if (size > 0) volumesSize += size;
    }
    var buildCache = 0;
    for (final raw in asList(json['BuildCache'])) {
      buildCache += asInt(asMap(raw)['Size']);
    }
    return DiskUsage(
      imagesSize: asInt(json['LayersSize'], imagesSize),
      imagesReclaimable: reclaimable,
      containersSize: containersSize,
      volumesSize: volumesSize,
      buildCacheSize: buildCache,
    );
  }
}
