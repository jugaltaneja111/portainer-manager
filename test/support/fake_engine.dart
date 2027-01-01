import 'package:dio/dio.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/docker_api.dart';
import 'package:ptmanager/data/api/portainer_api.dart';

import 'stub_adapter.dart';

/// Just enough of Docker behind Portainer to test sequences of calls.
class FakeEngine {
  FakeEngine() {
    adapter = StubAdapter(_handle);
  }

  late final StubAdapter adapter;

  /// By id. Values are inspect JSON.
  final Map<String, Map<String, dynamic>> containers = {};

  /// Tag to image id.
  final Map<String, String> images = {};

  /// Method and path (without the prefix) of every call, in order.
  final List<String> calls = [];

  /// Answers a call before the engine sees it; null passes it on.
  ResponseBody? Function(String call, RequestOptions options)? intercept;

  /// What a container is right after it started.
  Map<String, dynamic> Function(String id) stateAfterStart =
      (_) => {'Status': 'running', 'Running': true};

  int _created = 0;

  PortainerApi get api => PortainerApi(createDio(
        PortainerSession(
          baseUrl: 'http://ptr.test',
          mode: AuthMode.token,
          username: '',
          secret: 'ptr_x',
          allowBadCertificate: false,
        ),
        adapter: adapter,
      ));

  DockerApi get docker => api.docker(1);

  Map<String, dynamic>? named(String name) {
    for (final container in containers.values) {
      if (container['Name'] == '/$name') return container;
    }
    return null;
  }

  static const String _docker = '/api/endpoints/1/docker';

  ResponseBody _handle(RequestOptions options) {
    final call = '${options.method} '
        '${options.path.replaceFirst(_docker, '')}';
    calls.add(call);
    final answer = intercept?.call(call, options);
    if (answer != null) return answer;
    final path = options.path.replaceFirst(_docker, '');

    if (path == '/api/endpoints/1/registries') return jsonBody([]);
    if (path == '/images/json') {
      return jsonBody([
        for (final entry in images.entries)
          {
            'Id': entry.value,
            'RepoTags': [entry.key],
          },
      ]);
    }
    if (path == '/images/create') {
      return ResponseBody.fromString('{"status":"done"}\n', 200);
    }
    if (path == '/containers/json') {
      return jsonBody([
        for (final entry in containers.entries)
          {
            'Id': entry.key,
            'Names': [entry.value['Name']],
            'State': (entry.value['State'] as Map)['Status'],
            'Image': (entry.value['Config'] as Map?)?['Image'],
            'HostConfig': entry.value['HostConfig'],
          },
      ]);
    }
    if (path == '/containers/create') {
      final name = options.queryParameters['name'] as String;
      if (named(name) != null) return errorBody(409, message: 'name in use');
      final id = 'new${++_created}';
      final body = options.data as Map<String, dynamic>;
      containers[id] = {
        'Id': id,
        'Name': '/$name',
        'Config': {...body}..remove('HostConfig'),
        'HostConfig': body['HostConfig'],
        'State': {'Status': 'created', 'Running': false, 'ExitCode': 0},
      };
      return jsonBody({'Id': id}, statusCode: 201);
    }
    if (path.startsWith('/networks/')) return emptyBody();

    final parts = path.split('/');
    final id = parts[2];
    final container = containers[id];
    if (container == null) return errorBody(404, message: 'No such container');
    if (options.method == 'DELETE') {
      containers.remove(id);
      return emptyBody(statusCode: 204);
    }
    switch (parts[3]) {
      case 'json':
        return jsonBody(container);
      case 'rename':
        final name = options.queryParameters['name'] as String;
        if (named(name) != null) return errorBody(409, message: 'name in use');
        container['Name'] = '/$name';
      case 'start':
        container['State'] = stateAfterStart(id);
      case 'stop':
        container['State'] = {'Status': 'exited', 'Running': false};
        final host = container['HostConfig'] as Map?;
        if (host?['AutoRemove'] == true) containers.remove(id);
      case 'pause':
        container['State'] = {
          'Status': 'paused',
          'Running': true,
          'Paused': true,
        };
    }
    return emptyBody(statusCode: 204);
  }
}
