import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/errors.dart';
import '../../core/http_client.dart';
import '../models/models.dart';
import '../stream/docker_log_decoder.dart';
import '../stream/json_lines.dart';
import 'api_base.dart';

/// Docker Engine API calls for one environment, through Portainer's proxy
/// `/api/endpoints/{envId}/docker/...`.
class DockerApi extends ApiBase {
  DockerApi(super.dio, this.environmentId);

  final int environmentId;

  String get _p => '/api/endpoints/$environmentId/docker';

  /// Portainer's own Docker helpers live under `/api/docker/{envId}`.
  String get _helpers => '/api/docker/$environmentId';

  // ---- system ----

  Future<DockerDashboard> dashboard() async =>
      DockerDashboard.fromJson(await getJson('$_helpers/dashboard'));

  Future<DockerInfo> info() async =>
      DockerInfo.fromJson(await getJson('$_p/info'));

  Future<DiskUsage> diskUsage() async =>
      DiskUsage.fromJson(await getJson('$_p/system/df'));

  Future<Stream<DockerEvent>> events({
    required CancelToken cancelToken,
    DateTime? since,
  }) async {
    final stream = await openStream(
      'GET',
      '$_p/events',
      query: {
        if (since != null) 'since': since.millisecondsSinceEpoch ~/ 1000,
      },
      cancelToken: cancelToken,
    );
    return decodeJsonLines(stream).map(DockerEvent.fromJson);
  }

  // ---- containers ----

  Future<List<ContainerSummary>> containers({bool all = true}) async {
    final list = await getJsonList(
      '$_p/containers/json',
      query: {'all': all ? 1 : 0},
    );
    return list
        .map((item) => ContainerSummary.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<ContainerDetails> inspectContainer(String id) async =>
      ContainerDetails(await getJson('$_p/containers/$id/json'));

  Future<void> startContainer(String id) => post('$_p/containers/$id/start');

  /// Waits for the container's own stop timeout, which can be minutes.
  Future<void> stopContainer(String id) => post(
        '$_p/containers/$id/stop',
        receiveTimeout: kLongOperationTimeout,
      );

  Future<void> restartContainer(String id) => post(
        '$_p/containers/$id/restart',
        receiveTimeout: kLongOperationTimeout,
      );

  Future<void> killContainer(String id) => post('$_p/containers/$id/kill');

  Future<void> pauseContainer(String id) => post('$_p/containers/$id/pause');

  Future<void> unpauseContainer(String id) =>
      post('$_p/containers/$id/unpause');

  Future<void> removeContainer(
    String id, {
    bool force = false,
    bool removeVolumes = false,
  }) =>
      delete(
        '$_p/containers/$id',
        query: {'force': force, 'v': removeVolumes},
      );

  Future<void> renameContainer(String id, String name) =>
      post('$_p/containers/$id/rename', query: {'name': name});

  /// Creates a container and returns its id. [body] is the Engine API
  /// `ContainerCreate` payload.
  Future<String> createContainer(
    Map<String, dynamic> body, {
    String? name,
  }) async {
    final response = await postJson(
      '$_p/containers/create',
      data: body,
      query: {if (name != null && name.isNotEmpty) 'name': name},
    );
    return asString(response['Id']);
  }

  /// Portainer's recreate: same config, optionally with a freshly pulled
  /// image. Needs the full container id. Returns the new container.
  ///
  /// Portainer answers only when everything is done, and carries on when the
  /// caller stops waiting. Screens use `UpdateQueue` or `ContainerUpdater`,
  /// which cope with both. [onSent] is called once the request has left.
  Future<ContainerDetails> recreateContainer(
    String fullId, {
    bool pullImage = false,
    void Function()? onSent,
  }) async =>
      ContainerDetails(
        await postJson(
          '$_helpers/containers/$fullId/recreate',
          data: {'PullImage': pullImage},
          receiveTimeout: kLongOperationTimeout,
          onSent: onSent,
        ),
      );

  Future<void> pruneContainers() => post('$_p/containers/prune');

  /// The registry's current digest for [reference] (`name:tag`), fetched by
  /// the Docker engine (`GET /distribution/{name}/json`, a manifest HEAD, so
  /// it doesn't count against Docker Hub's pull limit).
  Future<String> registryDigest(String reference) async {
    final json = await getJson('$_p/distribution/$reference/json');
    final digest = asTrimmedOrNull(asMap(json['Descriptor'])['digest']);
    if (digest == null) throw const FormatException('No digest in response');
    return digest;
  }

  /// `ps` inside the container: titles and rows.
  Future<(List<String>, List<List<String>>)> top(String id) async {
    final json = await getJson('$_p/containers/$id/top');
    return (
      asStringList(json['Titles']),
      asList(json['Processes']).map(asStringList).toList(growable: false),
    );
  }

  Map<String, dynamic> _logQuery({
    required int tail,
    required bool timestamps,
    bool follow = false,
    DateTime? since,
  }) =>
      {
        'stdout': 1,
        'stderr': 1,
        'timestamps': timestamps ? 1 : 0,
        'tail': tail <= 0 ? 'all' : tail,
        if (follow) 'follow': 1,
        if (since != null) 'since': since.millisecondsSinceEpoch ~/ 1000,
      };

  Future<List<LogLine>> logs(
    String id, {
    required bool tty,
    int tail = 500,
    bool timestamps = false,
  }) async {
    final bytes = await getBytes(
      '$_p/containers/$id/logs',
      query: _logQuery(tail: tail, timestamps: timestamps),
    );
    return DockerLogDecoder.decodeAll(
      bytes,
      tty: tty,
      timestamps: timestamps,
    );
  }

  Future<Stream<LogLine>> followLogs(
    String id, {
    required bool tty,
    required CancelToken cancelToken,
    int tail = 500,
    bool timestamps = false,
  }) async {
    final stream = await openStream(
      'GET',
      '$_p/containers/$id/logs',
      query: _logQuery(tail: tail, timestamps: timestamps, follow: true),
      cancelToken: cancelToken,
    );
    return stream.cast<List<int>>().transform(
          DockerLogDecoder(tty: tty, timestamps: timestamps),
        );
  }

  Future<Stream<StatsSample>> statsStream(
    String id, {
    required CancelToken cancelToken,
  }) async {
    final stream = await openStream(
      'GET',
      '$_p/containers/$id/stats',
      query: {'stream': 1},
      cancelToken: cancelToken,
    );
    return decodeJsonLines(stream).map(StatsSample.fromJson);
  }

  /// Creates an exec instance for the console and returns its id.
  Future<String> createExec(
    String containerId, {
    required List<String> command,
    String? user,
    String? workingDir,
  }) async {
    final json = await postJson(
      '$_p/containers/$containerId/exec',
      data: {
        'AttachStdin': true,
        'AttachStdout': true,
        'AttachStderr': true,
        'Tty': true,
        'Cmd': command,
        if (user != null && user.isNotEmpty) 'User': user,
        if (workingDir != null && workingDir.isNotEmpty)
          'WorkingDir': workingDir,
      },
    );
    return asString(json['Id']);
  }

  Future<void> resizeExec(String execId,
          {required int rows, required int cols}) =>
      post('$_p/exec/$execId/resize', query: {'h': rows, 'w': cols});

  Future<void> resizeContainerTty(
    String containerId, {
    required int rows,
    required int cols,
  }) =>
      post('$_p/containers/$containerId/resize', query: {'h': rows, 'w': cols});

  // ---- images ----

  /// The registries saved in Portainer that this environment may use. Unlike
  /// `/api/registries` this is not limited to administrators.
  Future<List<Registry>> registries() async {
    final list = await getJsonList('/api/endpoints/$environmentId/registries');
    return list
        .map((item) => Registry.fromJson(asMap(item)))
        .toList(growable: false);
  }

  /// The saved registry whose login fits [reference], or null.
  Future<int?> registryIdFor(String reference) async {
    try {
      return matchRegistry(reference, await registries())?.id;
    } on AppError {
      return null; // Pull anonymously, as before.
    }
  }

  Future<List<ImageSummary>> images() async {
    final list = await getJsonList('$_p/images/json');
    return list
        .map((item) => ImageSummary.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<ImageDetails> inspectImage(String id) async {
    final json = await getJson('$_p/images/$id/json');
    final history = await getJsonList('$_p/images/$id/history');
    return ImageDetails(
      json,
      history
          .map((item) => ImageLayer.fromJson(asMap(item)))
          .toList(growable: false),
    );
  }

  /// Pulls `image[:tag]` and reports progress. Registry credentials go in
  /// `X-Registry-Auth`; Portainer adds them itself for registries it knows
  /// when [registryId] is set.
  Stream<PullProgress> pullImage(
    String reference, {
    required CancelToken cancelToken,
    int? registryId,
  }) async* {
    final (image, tag) = splitImageReference(reference);
    final stream = await openStream(
      'POST',
      '$_p/images/create',
      query: {'fromImage': image, 'tag': tag},
      headers: {
        'X-Registry-Auth': base64Url.encode(
          utf8.encode(jsonEncode({'registryId': registryId ?? 0})),
        ),
      },
      cancelToken: cancelToken,
      receiveTimeout: kLongOperationTimeout,
    );
    final layers = <String, (int, int)>{};
    var status = 'Pulling $image:$tag';
    await for (final event in decodeJsonLines(stream)) {
      final error = asTrimmedOrNull(event['error']);
      if (error != null) {
        yield PullProgress(status: status, layers: layers, error: error);
        return;
      }
      final id = asString(event['id']);
      final detail = asMap(event['progressDetail']);
      final current = asInt(detail['current']);
      final total = asInt(detail['total']);
      final text = asString(event['status']);
      if (id.isNotEmpty && total > 0) {
        layers[id] = (current, total);
      } else if (id.isNotEmpty &&
          (text == 'Pull complete' || text == 'Already exists')) {
        final previous = layers[id];
        if (previous != null) layers[id] = (previous.$2, previous.$2);
      }
      if (text.isNotEmpty) status = id.isEmpty ? text : '$text $id';
      yield PullProgress(status: status, layers: Map.of(layers));
    }
    yield PullProgress(status: status, layers: layers, done: true);
  }

  Future<void> tagImage(String id,
          {required String repo, required String tag}) =>
      post('$_p/images/$id/tag', query: {'repo': repo, 'tag': tag});

  Future<void> removeImage(String id, {bool force = false}) =>
      delete('$_p/images/$id', query: {'force': force});

  /// With [danglingOnly] false this removes every image no container uses.
  Future<int> pruneImages({bool danglingOnly = true}) async {
    final response = await post(
      '$_p/images/prune',
      query: {
        'filters': jsonEncode({
          'dangling': [danglingOnly ? 'true' : 'false'],
        }),
      },
    );
    return asInt(asMap(response.data)['SpaceReclaimed']);
  }

  // ---- volumes ----

  Future<List<VolumeSummary>> volumes() async {
    final json = await getJson('$_p/volumes');
    return asList(json['Volumes'])
        .map((item) => VolumeSummary.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<VolumeSummary> inspectVolume(String name) async =>
      VolumeSummary.fromJson(await getJson('$_p/volumes/$name'));

  Future<VolumeSummary> createVolume({
    required String name,
    String driver = 'local',
    Map<String, String> options = const {},
    Map<String, String> labels = const {},
  }) async =>
      VolumeSummary.fromJson(await postJson(
        '$_p/volumes/create',
        data: {
          'Name': name,
          'Driver': driver,
          'DriverOpts': options,
          'Labels': labels,
        },
      ));

  Future<void> removeVolume(String name, {bool force = false}) =>
      delete('$_p/volumes/$name', query: {'force': force});

  /// Docker 23+ only prunes anonymous volumes unless `all=true`.
  Future<int> pruneVolumes({bool all = false}) async {
    final response = await post(
      '$_p/volumes/prune',
      query: {
        if (all)
          'filters': jsonEncode({
            'all': ['true']
          }),
      },
    );
    return asInt(asMap(response.data)['SpaceReclaimed']);
  }

  // ---- networks ----

  Future<List<NetworkSummary>> networks() async {
    final list = await getJsonList('$_p/networks');
    return list
        .map((item) => NetworkSummary.fromJson(asMap(item)))
        .toList(growable: false);
  }

  Future<NetworkSummary> inspectNetwork(String id) async =>
      NetworkSummary.fromJson(await getJson('$_p/networks/$id'));

  Future<String> createNetwork({
    required String name,
    String driver = 'bridge',
    String? subnet,
    String? gateway,
    bool internal = false,
    bool attachable = false,
    Map<String, String> labels = const {},
  }) async {
    final json = await postJson(
      '$_p/networks/create',
      data: {
        'Name': name,
        'Driver': driver,
        'Internal': internal,
        'Attachable': attachable,
        'CheckDuplicate': true,
        'Labels': labels,
        if (subnet != null && subnet.isNotEmpty)
          'IPAM': {
            'Driver': 'default',
            'Config': [
              {
                'Subnet': subnet,
                if (gateway != null && gateway.isNotEmpty) 'Gateway': gateway,
              },
            ],
          },
      },
    );
    return asString(json['Id']);
  }

  Future<void> removeNetwork(String id) => delete('$_p/networks/$id');

  Future<void> pruneNetworks() => post('$_p/networks/prune');

  /// [endpoint] is the Engine's `EndpointSettings`: aliases, static IP, ….
  Future<void> connectNetwork(
    String networkId,
    String containerId, {
    Map<String, dynamic> endpoint = const {},
  }) =>
      post(
        '$_p/networks/$networkId/connect',
        data: {
          'Container': containerId,
          if (endpoint.isNotEmpty) 'EndpointConfig': endpoint,
        },
      );

  Future<void> disconnectNetwork(
    String networkId,
    String containerId, {
    bool force = false,
  }) =>
      post(
        '$_p/networks/$networkId/disconnect',
        data: {'Container': containerId, 'Force': force},
      );
}

/// The registry host and repository path of an image, the way Docker reads
/// them: `nginx:alpine` → `docker.io`, `library/nginx`.
(String, String) imageRepository(String reference) {
  final name = splitImageReference(splitImageReference(reference).$1).$1;
  final slash = name.indexOf('/');
  final first = slash < 0 ? '' : name.substring(0, slash);
  if (first.contains('.') || first.contains(':') || first == 'localhost') {
    final host = first == 'index.docker.io' ? 'docker.io' : first;
    final path = name.substring(slash + 1);
    return (
      host,
      host == 'docker.io' && !path.contains('/') ? 'library/$path' : path,
    );
  }
  return ('docker.io', slash < 0 ? 'library/$name' : name);
}

/// The registry in [registries] that has a login for [reference]. Follows
/// Portainer's own rules: the host must be the same and a path in the
/// registry's URL must match; Docker Hub prefers the account that owns the
/// repository.
Registry? matchRegistry(String reference, List<Registry> registries) {
  final (host, path) = imageRepository(reference);
  Registry? best;
  var bestScore = -1;
  for (final registry in registries) {
    if (!registry.authentication) continue;
    final url = registry.url
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    final slash = url.indexOf('/');
    final registryHost = slash < 0 ? url : url.substring(0, slash);
    final registryPath = slash < 0 ? '' : url.substring(slash + 1);
    if (registryHost.toLowerCase() != host.toLowerCase()) continue;
    if (registryPath.isNotEmpty &&
        path != registryPath &&
        !path.startsWith('$registryPath/')) {
      continue;
    }
    var score = registryPath.length;
    if (registry.username.isNotEmpty &&
        path.startsWith('${registry.username}/')) {
      score += 1000;
    }
    if (score > bestScore) {
      best = registry;
      bestScore = score;
    }
  }
  return best;
}

/// Splits `registry:5000/repo/name:tag@digest` into image and tag. A colon
/// after the last slash is the tag; one before it belongs to a registry port.
(String, String) splitImageReference(String reference) {
  final value = reference.trim();
  final at = value.indexOf('@');
  if (at >= 0) {
    return (value.substring(0, at), value.substring(at + 1));
  }
  final slash = value.lastIndexOf('/');
  final colon = value.lastIndexOf(':');
  if (colon > slash) {
    return (value.substring(0, colon), value.substring(colon + 1));
  }
  return (value, 'latest');
}
