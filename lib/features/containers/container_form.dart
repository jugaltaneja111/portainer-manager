import 'dart:convert';

import '../../data/models/models.dart';

/// What it takes to create a container that is based on an existing one: the
/// `ContainerCreate` payload, and the further networks to connect before it
/// starts (Docker below 25 accepts only one network at creation).
class ContainerPlan {
  const ContainerPlan(this.body, this.networks);

  final Map<String, dynamic> body;
  final List<NetworkAttachment> networks;
}

class NetworkAttachment {
  const NetworkAttachment({
    required this.name,
    required this.networkId,
    required this.endpoint,
  });

  final String name;
  final String networkId;

  /// The Engine's `EndpointSettings`, reduced to what was configured.
  final Map<String, dynamic> endpoint;

  /// What the API is asked for: names can be ambiguous, ids can't.
  String get reference => networkId.isEmpty ? name : networkId;
}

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

  /// The form has one line per entry, so it can't show these.
  static bool _multiLine(String value) => value.contains('\n');

  factory ContainerForm.fromDetails(ContainerDetails c) {
    final host = c.hostConfig;
    final restart = asMap(host['RestartPolicy']);
    final restartName = asString(restart['Name'], 'no');
    return ContainerForm(
      name: c.name,
      image: c.image,
      command: c.cmd.map(_quoteIfNeeded).join(' '),
      entrypoint: c.entrypoint.map(_quoteIfNeeded).join(' '),
      workingDir: c.workingDir,
      user: c.user,
      hostname: _ownHostname(c),
      ports: [for (final port in _portsOf(c)) port.line],
      publishAllPorts: asBool(host['PublishAllPorts']),
      env: [
        for (final line in c.env)
          if (!_multiLine(line)) line,
      ],
      labels: [
        for (final entry in c.labels.entries)
          if (!_isComposeLabel(entry.key) && !_multiLine(entry.value))
            '${entry.key}=${entry.value}',
      ],
      volumes: [for (final volume in _volumesOf(c)) volume.line],
      network: _mainNetwork(c),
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

  /// Quotes an argument so that [splitCommand] gives it back unchanged.
  static String _quoteIfNeeded(String part) {
    if (part.isNotEmpty && !part.contains(RegExp('[\\s"\']'))) return part;
    if (!part.contains('"')) return '"$part"';
    // Inside single quotes everything but a single quote is literal.
    return "'${part.replaceAll("'", "'\"'\"'")}'";
  }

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

  /// Returns an error message for the first invalid field, or null. Lines
  /// taken over unchanged from [original] are fine as they are, even in forms
  /// the parsers don't know (port ranges, IPv6 addresses).
  String? validate({ContainerForm? original}) {
    bool isNew(String line, List<String>? known) =>
        known == null || !_clean(known).contains(line.trim());
    if (image.trim().isEmpty) return 'Enter an image, e.g. nginx:alpine.';
    if (name.isNotEmpty &&
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*$').hasMatch(name)) {
      return 'Names may contain letters, digits, _ . and -, and must start '
          'with a letter or digit.';
    }
    for (final port in ports.where((p) => isNew(p, original?.ports))) {
      if (parsePort(port) == null) return 'Invalid port mapping "$port".';
    }
    for (final volume in volumes.where((v) => isNew(v, original?.volumes))) {
      if (parseVolume(volume) == null) return 'Invalid volume "$volume".';
    }
    for (final line in env.where(
        (line) => line.trim().isNotEmpty && isNew(line, original?.env))) {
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
          if (restartPolicy == 'on-failure' && !autoRemove)
            'MaximumRetryCount': 5,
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

  // ---- based on an existing container ----

  /// The payload for a copy of [source] with this form's changes.
  ///
  /// It starts from everything `docker inspect` reports and replaces only the
  /// fields that differ from what the form showed at first, so settings the
  /// form doesn't have (devices, health check, capabilities, DNS, logging, …)
  /// and lines nobody touched stay exactly as they were.
  ///
  /// [current] is a fresher inspect of the same container, for settings
  /// changed elsewhere while the form was open.
  ///
  /// With [replacing] the copy takes the original's place and keeps its
  /// identity too: compose labels, network aliases, static IP and MAC. A
  /// second container next to the original must not have those.
  ContainerPlan toPlan({
    required ContainerDetails source,
    ContainerDetails? current,
    required bool replacing,
  }) {
    final base = current ?? source;
    final original = ContainerForm.fromDetails(source);
    final config = _copy(base.config);
    final host = _copy(base.hostConfig);
    final typed = toCreateBody();
    final typedHost = asMap(typed['HostConfig']);

    void take(bool changed, Map<String, dynamic> into,
        Map<String, dynamic> from, List<String> keys) {
      if (!changed) return;
      for (final key in keys) {
        if (from.containsKey(key)) {
          into[key] = from[key];
        } else {
          into.remove(key);
        }
      }
    }

    config['Image'] = image.trim();
    take(command.trim() != original.command.trim(), config, typed, ['Cmd']);
    take(entrypoint.trim() != original.entrypoint.trim(), config, typed,
        ['Entrypoint']);
    take(workingDir.trim() != original.workingDir.trim(), config, typed,
        ['WorkingDir']);
    take(user.trim() != original.user.trim(), config, typed, ['User']);
    take(interactive != original.interactive, config, typed,
        ['Tty', 'OpenStdin']);
    take(publishAllPorts != original.publishAllPorts, host, typedHost,
        ['PublishAllPorts']);
    take(
        restartPolicy != original.restartPolicy ||
            autoRemove != original.autoRemove,
        host,
        typedHost,
        ['RestartPolicy']);
    take(autoRemove != original.autoRemove, host, typedHost, ['AutoRemove']);

    if (privileged != original.privileged) {
      host['Privileged'] = privileged;
      // Docker fills these in to match the privileged flag.
      host
        ..remove('MaskedPaths')
        ..remove('ReadonlyPaths');
      if (!privileged) {
        host['SecurityOpt'] = asStringList(host['SecurityOpt'])
            .where((option) => option != 'label=disable')
            .toList();
      }
    }
    if (memoryMb != original.memoryMb) _setMemory(host, typedHost);
    if (cpus != original.cpus) {
      take(true, host, typedHost, ['NanoCpus']);
      // Docker refuses both ways of limiting CPU time together.
      host
        ..remove('CpuQuota')
        ..remove('CpuPeriod');
    }

    _applyEnv(config, base, original);
    _applyLabels(config, base, original, replacing: replacing);
    _applyPorts(config, host, source, original);
    _applyVolumes(config, host, source);

    final networks = _applyNetworks(
      config,
      host,
      base,
      original,
      replacing: replacing,
    );
    final body = <String, dynamic>{...config, 'HostConfig': host};
    final main = networks.main;
    if (main != null && (main.endpoint.isNotEmpty || network != 'bridge')) {
      body['NetworkingConfig'] = {
        'EndpointsConfig': {main.name: main.endpoint},
      };
    }
    return ContainerPlan(body, networks.others);
  }

  static Map<String, dynamic> _copy(Map<String, dynamic> value) =>
      asMap(jsonDecode(jsonEncode(value)));

  static List<String> _clean(List<String> lines) => [
        for (final line in lines)
          if (line.trim().isNotEmpty) line.trim(),
      ];

  static bool _sameLines(List<String> a, List<String> b) {
    final left = _clean(a);
    final right = _clean(b);
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (left[i] != right[i]) return false;
    }
    return true;
  }

  static void _setMemory(
      Map<String, dynamic> host, Map<String, dynamic> typedHost) {
    final before = asInt(host['Memory']);
    final swap = asInt(host['MemorySwap']);
    final after = asInt(typedHost['Memory']);
    host['Memory'] = after;
    // MemorySwap is memory plus swap. Docker sets it to twice the memory when
    // it isn't given, and refuses one below the memory limit.
    if (swap > 0) {
      if (after == 0 || swap == before * 2 || swap < before) {
        host.remove('MemorySwap');
      } else {
        host['MemorySwap'] = after + swap - before;
      }
    }
    if (asInt(host['MemoryReservation']) > after && after > 0) {
      host.remove('MemoryReservation');
    }
  }

  void _applyEnv(
    Map<String, dynamic> config,
    ContainerDetails base,
    ContainerForm original,
  ) {
    if (_sameLines(env, original.env)) return;
    // Lines are trimmed in the form; untouched ones keep their exact value.
    final exact = {for (final line in original.env) line.trim(): line};
    final lines = [for (final line in _clean(env)) exact[line] ?? line];
    final names = {for (final line in lines) line.split('=').first};
    config['Env'] = [
      ...lines,
      for (final line in base.env)
        if (_multiLine(line) && !names.contains(line.split('=').first)) line,
    ];
  }

  void _applyLabels(
    Map<String, dynamic> config,
    ContainerDetails base,
    ContainerForm original, {
    required bool replacing,
  }) {
    final before = base.labels;
    final kept = <String, String>{
      for (final entry in before.entries)
        if (_isComposeLabel(entry.key)
            ? replacing
            : _multiLine(entry.value) || _sameLines(labels, original.labels))
          entry.key: entry.value,
    };
    if (!_sameLines(labels, original.labels)) {
      final exact = {for (final line in original.labels) line.trim(): line};
      for (final text in _clean(labels)) {
        final line = exact[text] ?? text;
        final index = line.indexOf('=');
        if (index < 0) {
          kept[line] = '';
        } else if (index > 0) {
          kept[line.substring(0, index).trim()] = line.substring(index + 1);
        }
      }
    }
    config['Labels'] = kept;
  }

  void _applyPorts(
    Map<String, dynamic> config,
    Map<String, dynamic> host,
    ContainerDetails source,
    ContainerForm original,
  ) {
    if (_sameLines(ports, original.ports)) return;
    final before = _portsOf(source);
    final unused = List.of(before);
    final exposed = Map<String, dynamic>.of(asMap(config['ExposedPorts']));
    final bindings = <String, List<dynamic>>{};
    final used = <String>{};
    for (final line in _clean(ports)) {
      final index = unused.indexWhere((port) => port.line.trim() == line);
      if (index >= 0) {
        final port = unused.removeAt(index);
        used.add(port.containerPort);
        final list = bindings.putIfAbsent(port.containerPort, () => []);
        if (port.binding != null) list.add(port.binding);
        continue;
      }
      final parsed = parsePort(line);
      if (parsed == null) continue;
      final (containerPort, hostIp, hostPort) = parsed;
      used.add(containerPort);
      exposed[containerPort] = <String, dynamic>{};
      if (hostPort.isNotEmpty || line.contains(':')) {
        bindings.putIfAbsent(containerPort, () => []).add({
          'HostIp': hostIp,
          'HostPort': hostPort,
        });
      }
    }
    for (final port in before) {
      if (!used.contains(port.containerPort)) {
        exposed.remove(port.containerPort);
      }
    }
    config['ExposedPorts'] = exposed;
    host['PortBindings'] = bindings;
  }

  void _applyVolumes(
    Map<String, dynamic> config,
    Map<String, dynamic> host,
    ContainerDetails source,
  ) {
    final before = _volumesOf(source);
    final unused = List.of(before);
    final binds = <String>[];
    final mounts = <Map<String, dynamic>>[];
    final targets = <String>{};
    for (final line in _clean(volumes)) {
      final index = unused.indexWhere((volume) => volume.line.trim() == line);
      if (index >= 0) {
        final volume = unused.removeAt(index);
        targets.add(volume.target);
        if (volume.bind != null) binds.add(volume.bind!);
        if (volume.mount != null) mounts.add(volume.mount!);
        continue;
      }
      final parsed = parseVolume(line);
      if (parsed == null) continue;
      final (from, target, readOnly, _) = parsed;
      targets.add(target);
      binds.add('$from:$target${readOnly ? ':ro' : ''}');
    }
    // What the form doesn't show, such as tmpfs, stays unless its place in
    // the container was given to something else.
    final shown = {for (final volume in before) volume.target};
    for (final raw in asList(host['Mounts'])) {
      final mount = asMap(raw);
      final target = _path(mount['Target']);
      if (!shown.contains(target) && !targets.contains(target)) {
        mounts.add(mount);
      }
    }
    final tmpfs = asMap(host['Tmpfs']);
    if (tmpfs.isNotEmpty) {
      host['Tmpfs'] = {
        for (final entry in tmpfs.entries)
          if (!targets.contains(entry.key)) entry.key: entry.value,
      };
    }
    host['Binds'] = binds;
    host['Mounts'] = mounts;
    final declared = asMap(config['Volumes']);
    config['Volumes'] = {
      for (final entry in declared.entries)
        if (!shown.contains(entry.key) || targets.contains(entry.key))
          entry.key: entry.value,
    };
  }

  /// Inspect cleans a mount's path, but repeats it as given in the config.
  static String _path(Object? value) {
    final path = asString(value);
    return path.length > 1 && path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
  }

  static bool _attachable(String network) =>
      network != 'host' &&
      network != 'none' &&
      !network.startsWith('container:');

  ({NetworkAttachment? main, List<NetworkAttachment> others}) _applyNetworks(
    Map<String, dynamic> config,
    Map<String, dynamic> host,
    ContainerDetails base,
    ContainerForm original, {
    required bool replacing,
  }) {
    final changed = network != original.network;
    host['NetworkMode'] = network;

    // The default hostname is the container's own id.
    final hostnameChanged = hostname.trim() != original.hostname.trim();
    if (hostnameChanged && hostname.trim().isNotEmpty) {
      config['Hostname'] = hostname.trim();
    } else if (hostnameChanged ||
        base.hostname == _shortId(base) ||
        (changed && !_attachable(original.network))) {
      config.remove('Hostname');
    }
    if (asString(host['UTSMode']) == 'host') config.remove('Hostname');

    if (!_attachable(network)) {
      config.remove('MacAddress');
      if (network.startsWith('container:')) {
        // These belong to the container whose network is shared, and Docker
        // refuses them here.
        config
          ..remove('Hostname')
          ..remove('ExposedPorts');
        host
          ..['PortBindings'] = <String, dynamic>{}
          ..['PublishAllPorts'] = false;
      }
      return (main: null, others: const []);
    }

    final attached = asMap(asMap(base.raw['NetworkSettings'])['Networks']);
    NetworkAttachment attachment(String name) {
      final raw = asMap(attached[name]);
      return NetworkAttachment(
        name: name,
        networkId: asString(raw['NetworkID']),
        endpoint: _endpoint(raw, base, replacing: replacing),
      );
    }

    var main = attachment(network);
    if (changed && !attached.containsKey(network)) {
      // Moving to another network: names other containers use still work
      // there, an address of the old network doesn't.
      final aliases = attachment(original.network).endpoint['Aliases'];
      main = NetworkAttachment(
        name: network,
        networkId: '',
        endpoint: {
          if (network != 'bridge' && aliases != null) 'Aliases': aliases,
        },
      );
    }
    // Docker below 25 has the MAC in the config only, newer ones in the
    // endpoint; both are accepted when they agree.
    final mac = asString(config['MacAddress']);
    if (mac.isNotEmpty) {
      if (replacing && !changed) {
        main = NetworkAttachment(
          name: main.name,
          networkId: main.networkId,
          endpoint: {...main.endpoint, 'MacAddress': mac},
        );
      } else {
        config.remove('MacAddress');
      }
    }
    return (
      main: main,
      others: [
        for (final name in attached.keys)
          if (name != network &&
              _attachable(name) &&
              !(changed && name == original.network))
            attachment(name),
      ],
    );
  }

  /// The configured part of an inspected endpoint; the rest is runtime state.
  static Map<String, dynamic> _endpoint(
    Map<String, dynamic> raw,
    ContainerDetails container, {
    required bool replacing,
  }) {
    final driverOptions = asMap(raw['DriverOpts']);
    final priority = asInt(raw['GwPriority']);
    final links = asStringList(raw['Links']);
    final result = <String, dynamic>{
      if (links.isNotEmpty) 'Links': links,
      if (driverOptions.isNotEmpty) 'DriverOpts': driverOptions,
      if (priority != 0) 'GwPriority': priority,
    };
    if (!replacing) return result;

    // Docker below 25 lists the container's own short id as an alias.
    final aliases = asStringList(raw['Aliases'])
        .where((alias) => alias != _shortId(container))
        .toList();
    if (aliases.isNotEmpty) result['Aliases'] = aliases;
    final ipam = asMap(raw['IPAMConfig']);
    if (ipam.isNotEmpty) result['IPAMConfig'] = ipam;
    final mac = asString(raw['MacAddress']);
    if (mac.isNotEmpty && !_isMacFromIp(mac, asString(raw['IPAddress']))) {
      result['MacAddress'] = mac;
    }
    return result;
  }

  /// Docker below 28 derives a MAC from the IP address (02:42 and the four
  /// bytes). Pinning such a MAC could clash with the container that gets the
  /// address next.
  static bool _isMacFromIp(String mac, String ip) {
    final bytes = ip.split('.').map(int.tryParse).toList();
    if (bytes.length != 4 || bytes.contains(null)) return false;
    final hex = bytes.map((b) => b!.toRadixString(16).padLeft(2, '0'));
    return mac.toLowerCase() == '02:42:${hex.join(':')}';
  }

  static String _shortId(ContainerDetails c) =>
      c.id.length > 12 ? c.id.substring(0, 12) : c.id;

  /// The hostname, if someone chose it.
  static String _ownHostname(ContainerDetails c) =>
      c.hostname == _shortId(c) || !_attachable(c.networkMode)
          ? ''
          : c.hostname;

  /// The network the container was created on, by name. If it has been
  /// disconnected from that one since, the first it is on now.
  static String _mainNetwork(ContainerDetails c) {
    final mode = c.networkMode.isEmpty || c.networkMode == 'default'
        ? 'bridge'
        : c.networkMode;
    if (!_attachable(mode)) return mode;
    final networks = c.networks;
    for (final network in networks) {
      if (network.name == mode) return mode;
    }
    for (final network in networks) {
      if (network.networkId == mode) return network.name;
    }
    return networks.isEmpty ? mode : networks.first.name;
  }

  static List<_PortLine> _portsOf(ContainerDetails c) {
    final result = <_PortLine>[];
    asMap(c.hostConfig['PortBindings']).forEach((containerPort, value) {
      final list = asList(value);
      if (list.isEmpty) {
        result.add(_PortLine(containerPort, containerPort, null));
        return;
      }
      for (final raw in list) {
        final binding = asMap(raw);
        final ip = asString(binding['HostIp']);
        final hostPort = asString(binding['HostPort']);
        final prefix = ip.isEmpty || ip == '0.0.0.0' ? '' : '$ip:';
        result.add(_PortLine(
          hostPort.isEmpty ? containerPort : '$prefix$hostPort:$containerPort',
          containerPort,
          binding,
        ));
      }
    });
    return result;
  }

  static List<_VolumeLine> _volumesOf(ContainerDetails c) {
    final host = c.hostConfig;
    final binds = asStringList(host['Binds']);
    final mounts = asList(host['Mounts']).map(asMap).toList();
    final declared = asMap(c.config['Volumes']);
    final inherits = asList(host['VolumesFrom']).isNotEmpty;
    final result = <_VolumeLine>[];
    for (final mount in c.mounts) {
      if (mount.type != 'volume' && mount.type != 'bind') continue;
      final target = mount.destination;
      final from =
          mount.type == 'volume' ? (mount.name ?? mount.source) : mount.source;
      final line = '$from:$target${mount.readWrite ? '' : ':ro'}';

      final bind = binds
          .where((b) => b.endsWith(':$target') || b.contains(':$target:'))
          .firstOrNull;
      final configured =
          mounts.where((m) => _path(m['Target']) == target).firstOrNull;
      if (bind != null) {
        result.add(_VolumeLine(line, target, bind: bind));
      } else if (configured != null) {
        result.add(_VolumeLine(line, target, mount: {
          ...configured,
          // An anonymous volume: name it, or the copy would start empty.
          if (asString(configured['Source']).isEmpty) 'Source': from,
        }));
      } else if (inherits && !declared.containsKey(target)) {
        // Comes with --volumes-from, which is kept as it is.
        result.add(_VolumeLine(line, target));
      } else {
        result.add(_VolumeLine(line, target, bind: line));
      }
    }
    return result;
  }

  /// What a copy keeps although the form has no field for it, in words.
  static List<String> keptSettings(
    ContainerDetails c, {
    required bool replacing,
  }) {
    final host = c.hostConfig;
    bool has(String key) {
      final value = host[key];
      return value is List && value.isNotEmpty ||
          value is Map && value.isNotEmpty;
    }

    final main = _mainNetwork(c);
    final others = [
      if (_attachable(main))
        for (final network in c.networks)
          if (network.name != main) network.name,
    ];
    final test = asStringList(asMap(c.config['Healthcheck'])['Test']);
    final log = asString(asMap(host['LogConfig'])['Type']);
    final hiddenEnv = c.env.where(_multiLine).length;
    return [
      if (others.isNotEmpty) 'networks ${others.join(', ')}',
      if (has('Devices') || has('DeviceRequests')) 'devices',
      if (test.isNotEmpty && test.first != 'NONE') 'health check',
      if (has('CapAdd') || has('CapDrop')) 'capabilities',
      if (has('SecurityOpt')) 'security options',
      if (has('ExtraHosts')) 'extra hosts',
      if (has('Dns') || has('DnsSearch') || has('DnsOptions')) 'DNS',
      if (has('Tmpfs')) 'tmpfs',
      if (has('Sysctls')) 'sysctls',
      if (has('Ulimits')) 'ulimits',
      if (log.isNotEmpty && log != 'json-file') 'logging ($log)',
      if (hiddenEnv > 0) '$hiddenEnv multi-line variables',
      if (replacing && c.composeProject != null)
        'membership of stack ${c.composeProject}',
    ];
  }
}

class _PortLine {
  const _PortLine(this.line, this.containerPort, this.binding);

  final String line;
  final String containerPort;
  final Map<String, dynamic>? binding;
}

class _VolumeLine {
  const _VolumeLine(this.line, this.target, {this.bind, this.mount});

  final String line;
  final String target;
  final String? bind;
  final Map<String, dynamic>? mount;
}
