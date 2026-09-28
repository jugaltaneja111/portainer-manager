import '../../data/models/models.dart';

/// Editable state of the "create container" form, and its mapping to the
/// Docker `ContainerCreate` payload. Pure Dart so it is unit-tested.
class ContainerForm {
  ContainerForm({
    this.name = '',
    this.image = '',
    this.pullImage = true,
    this.command = '',
    this.entrypoint = '',
    this.workingDir = '',
    this.user = '',
    this.hostname = '',
    List<String>? ports,
    this.publishAllPorts = false,
    List<String>? env,
    List<String>? labels,
    List<String>? volumes,
    this.network = 'bridge',
    this.restartPolicy = 'unless-stopped',
    this.memoryMb = 0,
    this.cpus = 0,
    this.privileged = false,
    this.interactive = false,
    this.autoRemove = false,
    this.startAfterCreate = true,
  })  : ports = ports ?? [],
        env = env ?? [],
        labels = labels ?? [],
        volumes = volumes ?? [];

  String name;
  String image;
  bool pullImage;
  String command;
  String entrypoint;
  String workingDir;
  String user;
  String hostname;

  /// `[ip:]hostPort:containerPort[/proto]` or `containerPort[/proto]`.
  List<String> ports;
  bool publishAllPorts;

  /// `KEY=value`.
  List<String> env;

  /// `key=value`.
  List<String> labels;

  /// `volumeName:/path[:ro]` or `/host/path:/path[:ro]`.
  List<String> volumes;
  String network;

  /// no, always, unless-stopped, on-failure
  String restartPolicy;
  int memoryMb;
  double cpus;
  bool privileged;

  /// `-it`: TTY and stdin open.
  bool interactive;
  bool autoRemove;
  bool startAfterCreate;

  static const List<String> restartPolicies = [
    'no',
    'always',
    'unless-stopped',
    'on-failure',
  ];

  /// Labels Docker Compose sets; copying them would make a duplicate look
  /// like part of the original stack.
  static bool _isComposeLabel(String key) =>
      key.startsWith('com.docker.compose.');

  factory ContainerForm.fromDetails(ContainerDetails c) {
    final host = c.hostConfig;
    final ports = <String>[];
    final bindings = asMap(host['PortBindings']);
    bindings.forEach((containerPort, value) {
      final list = asList(value);
      if (list.isEmpty) {
        ports.add(containerPort);
        return;
      }
      for (final raw in list) {
        final binding = asMap(raw);
        final ip = asString(binding['HostIp']);
        final hostPort = asString(binding['HostPort']);
        final prefix = ip.isEmpty || ip == '0.0.0.0' ? '' : '$ip:';
        ports.add(hostPort.isEmpty
            ? containerPort
            : '$prefix$hostPort:$containerPort');
      }
    });
    final volumes = <String>[
      for (final mount in c.mounts)
        if (mount.type == 'volume' || mount.type == 'bind')
          '${mount.type == 'volume' ? (mount.name ?? mount.source) : mount.source}'
              ':${mount.destination}${mount.readWrite ? '' : ':ro'}',
    ];
    final restart = asMap(host['RestartPolicy']);
    final restartName = asString(restart['Name'], 'no');
    return ContainerForm(
      name: c.name,
      image: c.image,
      command: c.cmd.map(_quoteIfNeeded).join(' '),
      entrypoint: c.entrypoint.map(_quoteIfNeeded).join(' '),
      workingDir: c.workingDir,
      user: c.user,
      ports: ports,
      publishAllPorts: asBool(host['PublishAllPorts']),
      env: List.of(c.env),
      labels: [
        for (final entry in c.labels.entries)
          if (!_isComposeLabel(entry.key)) '${entry.key}=${entry.value}',
      ],
      volumes: volumes,
      network: c.networkMode.isEmpty || c.networkMode == 'default'
          ? 'bridge'
          : c.networkMode,
      restartPolicy: restartPolicies.contains(restartName) ? restartName : 'no',
      memoryMb: c.memoryLimit ~/ (1024 * 1024),
      cpus: c.nanoCpus / 1e9,
      privileged: c.privileged,
      interactive: c.tty && c.openStdin,
      autoRemove: asBool(host['AutoRemove']),
    );
  }

  factory ContainerForm.fromTemplate(AppTemplate template) {
    return ContainerForm(
      name: template.name,
      image: template.image,
      ports: template.ports.map((port) {
        // Templates list "80/tcp" or "8080:80/tcp".
        final parts = port.split(':');
        return parts.length == 1 ? '${_portNumber(port)}:$port' : port;
      }).toList(),
      env: [
        for (final env in template.env) '${env.name}=${env.initialValue}',
      ],
      volumes: [
        for (final volume in template.volumes)
          if (volume.bind != null)
            '${volume.bind}:${volume.container}${volume.readOnly ? ':ro' : ''}',
      ],
      restartPolicy: restartPolicies.contains(template.restartPolicy)
          ? template.restartPolicy
          : 'unless-stopped',
    );
  }

  static String _portNumber(String port) => port.split('/').first;

  static String _quoteIfNeeded(String part) =>
      part.contains(' ') ? '"$part"' : part;

  /// Splits a command line the way a shell would for simple cases:
  /// whitespace separates, double or single quotes group.
  static List<String> splitCommand(String text) {
    final result = <String>[];
    final current = StringBuffer();
    String? quote;
    var hasToken = false;
    for (final char in text.split('')) {
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          current.write(char);
        }
      } else if (char == '"' || char == "'") {
        quote = char;
        hasToken = true;
      } else if (char.trim().isEmpty) {
        if (hasToken || current.isNotEmpty) {
          result.add(current.toString());
          current.clear();
          hasToken = false;
        }
      } else {
        current.write(char);
        hasToken = true;
      }
    }
    if (hasToken || current.isNotEmpty) result.add(current.toString());
    return result;
  }

  /// Returns an error message for the first invalid field, or null.
  String? validate() {
    if (image.trim().isEmpty) return 'Enter an image, e.g. nginx:alpine.';
    if (name.isNotEmpty &&
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*$').hasMatch(name)) {
      return 'Names may contain letters, digits, _ . and -, and must start '
          'with a letter or digit.';
    }
    for (final port in ports) {
      if (parsePort(port) == null) return 'Invalid port mapping "$port".';
    }
    for (final volume in volumes) {
      if (parseVolume(volume) == null) return 'Invalid volume "$volume".';
    }
    for (final line in env.where((line) => line.trim().isNotEmpty)) {
      if (!line.contains('=') || line.startsWith('=')) {
        return 'Environment lines need KEY=value: "$line".';
      }
    }
    return null;
  }

  /// "8080:80/tcp" → (containerPort "80/tcp", host ip, host port).
  static (String, String, String)? parsePort(String text) {
    final value = text.trim();
    if (value.isEmpty) return null;
    var proto = 'tcp';
    var body = value;
    final slash = value.lastIndexOf('/');
    if (slash > 0) {
      proto = value.substring(slash + 1).toLowerCase();
      body = value.substring(0, slash);
      if (proto != 'tcp' && proto != 'udp' && proto != 'sctp') return null;
    }
    final parts = body.split(':');
    bool isPort(String p) {
      final n = int.tryParse(p);
      return n != null && n > 0 && n < 65536;
    }

    switch (parts.length) {
      case 1:
        return isPort(parts[0]) ? ('${parts[0]}/$proto', '', '') : null;
      case 2:
        if (!isPort(parts[1]) || (parts[0].isNotEmpty && !isPort(parts[0]))) {
          return null;
        }
        return ('${parts[1]}/$proto', '', parts[0]);
      case 3:
        if (!isPort(parts[2]) || (parts[1].isNotEmpty && !isPort(parts[1]))) {
          return null;
        }
        return ('${parts[2]}/$proto', parts[0], parts[1]);
      default:
        return null;
    }
  }

  /// "data:/var/lib/x:ro" → (source, target, readOnly, isBind).
  static (String, String, bool, bool)? parseVolume(String text) {
    final parts = text.trim().split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    final source = parts[0].trim();
    final target = parts[1].trim();
    if (source.isEmpty || !target.startsWith('/')) return null;
    final readOnly = parts.length == 3 && parts[2].trim() == 'ro';
    if (parts.length == 3 && !readOnly && parts[2].trim() != 'rw') return null;
    final isBind = source.startsWith('/') ||
        source.startsWith('./') ||
        source.startsWith('~');
    return (source, target, readOnly, isBind);
  }

  Map<String, dynamic> toCreateBody() {
    final exposed = <String, dynamic>{};
    final bindings = <String, List<Map<String, String>>>{};
    for (final port in ports) {
      final parsed = parsePort(port);
      if (parsed == null) continue;
      final (containerPort, hostIp, hostPort) = parsed;
      exposed[containerPort] = <String, dynamic>{};
      if (hostPort.isNotEmpty || port.contains(':')) {
        bindings.putIfAbsent(containerPort, () => []).add({
          'HostIp': hostIp,
          'HostPort': hostPort,
        });
      }
    }
    final binds = <String>[];
    final volumes = <String, dynamic>{};
    for (final volume in this.volumes) {
      final parsed = parseVolume(volume);
      if (parsed == null) continue;
      final (source, target, readOnly, _) = parsed;
      binds.add('$source:$target${readOnly ? ':ro' : ''}');
      volumes[target] = <String, dynamic>{};
    }
    final labelMap = <String, String>{};
    for (final line in labels) {
      final index = line.indexOf('=');
      if (index <= 0) continue;
      labelMap[line.substring(0, index).trim()] = line.substring(index + 1);
    }
    final cmd = splitCommand(command);
    final entry = splitCommand(entrypoint);
    final predefined = network == 'bridge' ||
        network == 'host' ||
        network == 'none' ||
        network.startsWith('container:');

    return {
      'Image': image.trim(),
      if (cmd.isNotEmpty) 'Cmd': cmd,
      if (entry.isNotEmpty) 'Entrypoint': entry,
      if (workingDir.trim().isNotEmpty) 'WorkingDir': workingDir.trim(),
      if (user.trim().isNotEmpty) 'User': user.trim(),
      if (hostname.trim().isNotEmpty) 'Hostname': hostname.trim(),
      'Env': env.where((line) => line.trim().isNotEmpty).toList(),
      'Labels': labelMap,
      'ExposedPorts': exposed,
      'Volumes': volumes,
      'Tty': interactive,
      'OpenStdin': interactive,
      'AttachStdin': false,
      'AttachStdout': true,
      'AttachStderr': true,
      'HostConfig': {
        'PortBindings': bindings,
        'PublishAllPorts': publishAllPorts,
        'Binds': binds,
        'NetworkMode': network,
        'RestartPolicy': {
          'Name': autoRemove ? 'no' : restartPolicy,
          if (restartPolicy == 'on-failure') 'MaximumRetryCount': 5,
        },
        'Privileged': privileged,
        'AutoRemove': autoRemove,
        if (memoryMb > 0) 'Memory': memoryMb * 1024 * 1024,
        if (cpus > 0) 'NanoCpus': (cpus * 1e9).round(),
      },
      if (!predefined)
        'NetworkingConfig': {
          'EndpointsConfig': {network: <String, dynamic>{}},
        },
    };
  }
}
