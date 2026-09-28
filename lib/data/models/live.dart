import 'json_utils.dart';

/// One Docker event from `GET /events`.
class DockerEvent {
  const DockerEvent({
    required this.type,
    required this.action,
    required this.actorId,
    required this.attributes,
    required this.time,
  });

  final String type;
  final String action;
  final String actorId;
  final Map<String, String> attributes;
  final DateTime time;

  String get actorName => attributes['name'] ?? attributes['image'] ?? actorId;

  factory DockerEvent.fromJson(Map<String, dynamic> json) {
    final actor = asMap(json['Actor']);
    final nanos = asIntOrNull(json['timeNano']);
    final seconds = asInt(json['time']);
    return DockerEvent(
      type: asString(json['Type']),
      action: asString(json['Action'], asString(json['status'])),
      actorId: asString(actor['ID'], asString(json['id'])),
      attributes: asStringMap(actor['Attributes']),
      time: nanos != null
          ? DateTime.fromMicrosecondsSinceEpoch(nanos ~/ 1000)
          : DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
    );
  }
}

/// One `GET /containers/{id}/stats` sample reduced to what the charts need.
class StatsSample {
  const StatsSample({
    required this.time,
    required this.cpuPercent,
    required this.memoryUsage,
    required this.memoryLimit,
    required this.networkRx,
    required this.networkTx,
    required this.blockRead,
    required this.blockWrite,
    required this.pids,
  });

  final DateTime time;

  /// Percent of one CPU × number of CPUs, like `docker stats`.
  final double cpuPercent;
  final int memoryUsage;
  final int memoryLimit;

  /// Cumulative byte counters; rates come from two samples.
  final int networkRx;
  final int networkTx;
  final int blockRead;
  final int blockWrite;
  final int pids;

  double get memoryPercent =>
      memoryLimit <= 0 ? 0 : memoryUsage * 100 / memoryLimit;

  /// Implements the `docker stats` formulas:
  /// CPU% = Δcontainer / Δsystem × online CPUs × 100, and memory = usage
  /// minus page cache (`inactive_file` on cgroup v2, `cache` on v1).
  factory StatsSample.fromJson(Map<String, dynamic> json, {DateTime? now}) {
    final cpu = asMap(json['cpu_stats']);
    final preCpu = asMap(json['precpu_stats']);
    final cpuDelta = asDouble(asMap(cpu['cpu_usage'])['total_usage']) -
        asDouble(asMap(preCpu['cpu_usage'])['total_usage']);
    final systemDelta = asDouble(cpu['system_cpu_usage']) -
        asDouble(preCpu['system_cpu_usage']);
    var onlineCpus = asInt(cpu['online_cpus']);
    if (onlineCpus == 0) {
      onlineCpus = asList(asMap(cpu['cpu_usage'])['percpu_usage']).length;
    }
    if (onlineCpus == 0) onlineCpus = 1;
    // The first sample of a stream has an empty precpu_stats; measuring from
    // zero would show a false spike.
    final hasPrevious = asDouble(preCpu['system_cpu_usage']) > 0;
    final cpuPercent = hasPrevious && cpuDelta > 0 && systemDelta > 0
        ? cpuDelta / systemDelta * onlineCpus * 100
        : 0.0;

    final memory = asMap(json['memory_stats']);
    final memoryStats = asMap(memory['stats']);
    final cache = memoryStats.containsKey('inactive_file')
        ? asInt(memoryStats['inactive_file'])
        : asInt(memoryStats['cache']);
    final usage = asInt(memory['usage']);

    var rx = 0;
    var tx = 0;
    asMap(json['networks']).forEach((_, value) {
      final network = asMap(value);
      rx += asInt(network['rx_bytes']);
      tx += asInt(network['tx_bytes']);
    });

    var read = 0;
    var write = 0;
    for (final item
        in asList(asMap(json['blkio_stats'])['io_service_bytes_recursive'])) {
      final entry = asMap(item);
      final op = asString(entry['op']).toLowerCase();
      if (op == 'read') read += asInt(entry['value']);
      if (op == 'write') write += asInt(entry['value']);
    }

    return StatsSample(
      time: asDate(json['read']) ?? now ?? DateTime.now(),
      cpuPercent: cpuPercent,
      memoryUsage: usage > cache ? usage - cache : usage,
      memoryLimit: asInt(memory['limit']),
      networkRx: rx,
      networkTx: tx,
      blockRead: read,
      blockWrite: write,
      pids: asInt(asMap(json['pids_stats'])['current']),
    );
  }
}

/// A line of container output.
class LogLine {
  const LogLine(this.text, {this.stderr = false, this.timestamp});

  final String text;
  final bool stderr;
  final DateTime? timestamp;
}

/// Progress of `POST /images/create`, aggregated over all layers.
class PullProgress {
  const PullProgress({
    required this.status,
    required this.layers,
    this.error,
    this.done = false,
  });

  final String status;

  /// layer id → (current, total) bytes while downloading.
  final Map<String, (int, int)> layers;
  final String? error;
  final bool done;

  double? get fraction {
    var current = 0;
    var total = 0;
    for (final (layerCurrent, layerTotal) in layers.values) {
      if (layerTotal <= 0) continue;
      current += layerCurrent;
      total += layerTotal;
    }
    if (total == 0) return null;
    return (current / total).clamp(0, 1).toDouble();
  }
}
