import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/docker_api.dart';
import 'package:ptmanager/data/api/portainer_api.dart';
import 'package:ptmanager/data/models/models.dart';

import '../support/stub_adapter.dart';

(PortainerApi, StubAdapter) apiWith(
    ResponseBody Function(RequestOptions options) handler) {
  final adapter = StubAdapter(handler);
  final session = PortainerSession(
    baseUrl: 'http://ptr.test',
    mode: AuthMode.token,
    username: '',
    secret: 'ptr_x',
    allowBadCertificate: false,
    loginDio: Dio()..httpClientAdapter = adapter,
  );
  return (PortainerApi(createDio(session, adapter: adapter)), adapter);
}

void main() {
  test('docker calls go through the environment proxy', () async {
    final (api, adapter) = apiWith((options) => jsonBody([]));
    await api.docker(3).containers();
    expect(adapter.lastRequest.path, '/api/endpoints/3/docker/containers/json');
    expect(adapter.lastRequest.queryParameters, {'all': 1});
  });

  test('304 from start/stop counts as success', () async {
    final (api, adapter) = apiWith((options) => emptyBody(statusCode: 304));
    await api.docker(1).startContainer('abc');
    expect(adapter.lastRequest.method, 'POST');
    expect(adapter.lastRequest.path,
        '/api/endpoints/1/docker/containers/abc/start');
  });

  test('remove passes force and volume flags', () async {
    final (api, adapter) = apiWith((options) => emptyBody(statusCode: 204));
    await api
        .docker(1)
        .removeContainer('abc', force: true, removeVolumes: true);
    expect(adapter.lastRequest.method, 'DELETE');
    expect(adapter.lastRequest.queryParameters, {'force': true, 'v': true});
  });

  test('recreate uses Portainer\'s helper route', () async {
    final (api, adapter) =
        apiWith((options) => jsonBody({'Id': 'new', 'Name': '/web'}));
    final created =
        await api.docker(1).recreateContainer('full', pullImage: true);
    expect(adapter.lastRequest.path, '/api/docker/1/containers/full/recreate');
    expect(adapter.lastRequest.data, {'PullImage': true});
    expect(created.id, 'new');
  });

  test('create compose stack sends endpointId and env', () async {
    final (api, adapter) =
        apiWith((options) => jsonBody({'Id': 9, 'Name': 'x'}));
    final stack = await api.createComposeStack(
      environmentId: 1,
      name: 'x',
      composeFile: 'services: {}',
      env: const [EnvVar('A', 'b')],
    );
    expect(stack.id, 9);
    expect(adapter.lastRequest.path, '/api/stacks/create/standalone/string');
    expect(adapter.lastRequest.queryParameters, {'endpointId': 1});
    expect((adapter.lastRequest.data as Map)['env'], [
      {'name': 'A', 'value': 'b'},
    ]);
  });

  test('pull streams progress and sends the registry header', () async {
    final lines = [
      {'status': 'Pulling from library/busybox', 'id': 'latest'},
      {
        'status': 'Downloading',
        'id': 'l1',
        'progressDetail': {'current': 50, 'total': 100},
      },
      {'status': 'Pull complete', 'id': 'l1'},
      {'status': 'Status: Downloaded newer image for busybox:latest'},
    ].map(jsonEncode).join('\n');
    final (api, adapter) =
        apiWith((options) => ResponseBody.fromString(lines, 200));
    final events = await api
        .docker(1)
        .pullImage('busybox', cancelToken: CancelToken(), registryId: 2)
        .toList();
    final header = adapter.lastRequest.headers['X-Registry-Auth'] as String;
    expect(
        jsonDecode(utf8.decode(base64Url.decode(header))), {'registryId': 2});
    expect(adapter.lastRequest.queryParameters,
        {'fromImage': 'busybox', 'tag': 'latest'});
    expect(events.last.done, isTrue);
    expect(events.last.fraction, 1.0);
  });

  test('a pull error inside the stream is reported', () async {
    final (api, _) = apiWith((options) => ResponseBody.fromString(
        '{"error":"pull access denied for nope"}\n', 200));
    final events = await api
        .docker(1)
        .pullImage('nope', cancelToken: CancelToken())
        .toList();
    expect(events.last.error, contains('denied'));
  });

  test('streamed error bodies keep their message', () async {
    final (api, _) = apiWith((options) => ResponseBody.fromString(
          '{"message":"No such container: ghost"}',
          404,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        ));
    await expectLater(
      api.docker(1).statsStream('ghost', cancelToken: CancelToken()),
      throwsA(isA<AppError>()
          .having((e) => e.kind, 'kind', AppErrorKind.notFound)
          .having((e) => e.message, 'message', 'No such container: ghost')),
    );
  });

  test('deploys and stops may take longer than ordinary requests', () async {
    final (api, adapter) =
        apiWith((options) => jsonBody({'Id': 9, 'Name': 'x'}));
    await api.docker(1).stopContainer('a');
    expect(adapter.lastRequest.receiveTimeout, kLongOperationTimeout);
    await api.updateStack(9,
        environmentId: 1, composeFile: 'services: {}', env: const []);
    expect(adapter.lastRequest.receiveTimeout, kLongOperationTimeout);
    await api.stack(9);
    expect(adapter.lastRequest.receiveTimeout, kReceiveTimeout);
  });

  test('the saved prune option is read', () {
    expect(PortainerStack.fromJson({'Id': 1}).prune, isFalse);
    expect(PortainerStack.fromJson({'Id': 1, 'Option': null}).prune, isFalse);
    expect(
      PortainerStack.fromJson({
        'Id': 1,
        'Option': {'Prune': true},
      }).prune,
      isTrue,
    );
  });

  group('matchRegistry', () {
    Registry registry(int id, String url,
            {String user = 'me', bool login = true}) =>
        Registry(
          id: id,
          name: '$id',
          type: 3,
          url: url,
          authentication: login,
          username: user,
        );

    test('reads image names the way Docker does', () {
      expect(imageRepository('nginx'), ('docker.io', 'library/nginx'));
      expect(imageRepository('owner/app:1'), ('docker.io', 'owner/app'));
      expect(
          imageRepository('docker.io/nginx:1'), ('docker.io', 'library/nginx'));
      expect(imageRepository('ghcr.io/owner/app:1@sha256:ab'),
          ('ghcr.io', 'owner/app'));
      expect(imageRepository('localhost:5000/a/b'), ('localhost:5000', 'a/b'));
    });

    test('needs the same host, a fitting path and a login', () {
      final all = [
        registry(1, 'docker.io', user: 'other'),
        registry(2, 'docker.io', user: 'owner'),
        registry(3, 'https://registry.example.com/team'),
        registry(4, 'quay.io', login: false),
      ];
      expect(matchRegistry('nginx', all)?.id, 1);
      expect(matchRegistry('owner/app', all)?.id, 2);
      expect(matchRegistry('registry.example.com/team/x', all)?.id, 3);
      expect(matchRegistry('registry.example.com/teams/x', all), isNull);
      expect(matchRegistry('quay.io/x/y', all), isNull);
      expect(matchRegistry('evil.example/docker.io/x', all), isNull);
    });
  });
}
