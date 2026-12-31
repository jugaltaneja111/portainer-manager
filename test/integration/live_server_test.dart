// Runs the real API layer against the disposable Portainer from
// docker-compose.yml, whose only environment is a docker:dind sidecar.
//
//   docker compose up -d
//   PTR_TEST_URL=http://localhost:9100 scripts/flutter.sh flutter test test/integration
//
// Skipped unless PTR_TEST_URL is set. It creates and deletes containers,
// stacks, volumes and users, so never point it at a real Portainer.
//
// Restarts wait for Docker's 10 s stop timeout (sh as PID 1 ignores SIGTERM),
// so tests get more than the default 30 s.
@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/docker_api.dart';
import 'package:ptmanager/data/api/exec_socket.dart';
import 'package:ptmanager/data/api/portainer_api.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/containers/container_deployer.dart';
import 'package:ptmanager/features/containers/container_form.dart';
import 'package:ptmanager/features/containers/container_updater.dart';

final String? _url = Platform.environment['PTR_TEST_URL'];
final String _user = Platform.environment['PTR_TEST_USER'] ?? 'admin';
final String _password =
    Platform.environment['PTR_TEST_PASSWORD'] ?? 'testpass12345';

final String _suffix = DateTime.now().millisecondsSinceEpoch.toRadixString(36);

/// For tear-downs: the object may already be gone.
Future<void> _quietly(Future<void> Function() action) async {
  try {
    await action();
  } catch (_) {}
}

/// Create and update return while Portainer is still deploying (status 3).
Future<PortainerStack> _settled(PortainerApi api, int id) async {
  for (var i = 0; i < 60; i++) {
    final stack = await api.stack(id);
    if (!stack.deploying) return stack;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  throw TimeoutException('stack $id still deploying');
}

void main() {
  final skip = _url == null ? 'PTR_TEST_URL is not set' : false;
  late PortainerSession session;
  late PortainerApi api;
  late DockerApi docker;

  setUpAll(() async {
    if (_url == null) return;
    session = PortainerSession(
      baseUrl: normalizeBaseUrl(_url!),
      mode: AuthMode.password,
      username: _user,
      secret: _password,
      allowBadCertificate: true,
    );
    api = PortainerApi(createDio(session));
    final environments = await api.environments();
    final dind = environments.firstWhere(
      (env) => env.url.startsWith('tcp://dind'),
      orElse: () => throw StateError(
        'No dind environment: this does not look like the ptr-test instance.',
      ),
    );
    docker = api.docker(dind.id);
  });

  group('live Portainer', () {
    test('session, version and environment', () async {
      final status = await api.status();
      expect(status.version, isNotEmpty);
      final me = await api.me();
      expect(me.username, _user);
      expect(me.isAdmin, isTrue);
      final version = await api.version();
      expect(version.edition, 'CE');
      final info = await docker.info();
      expect(info.serverVersion, isNotEmpty);
      final dashboard = await docker.dashboard();
      expect(dashboard.totalContainers, greaterThan(0));
      await docker.diskUsage();
    });

    test('container lifecycle with logs, stats and recreate', () async {
      final name = 'it-$_suffix';
      final form = ContainerForm(
        name: name,
        image: 'alpine:3.20',
        command: 'sh -c "while true; do echo out; echo err >&2; sleep 1; done"',
        env: ['HELLO=world'],
        labels: ['it=1'],
        restartPolicy: 'no',
      );
      expect(form.validate(), isNull);
      final id = await docker.createContainer(form.toCreateBody(), name: name);
      addTearDown(
          () => _quietly(() => docker.removeContainer(id, force: true)));

      await docker.startContainer(id);
      await docker.startContainer(id); // 304 counts as success
      var details = await docker.inspectContainer(id);
      expect(details.running, isTrue);
      expect(details.env, contains('HELLO=world'));
      expect(details.labels['it'], '1');

      await Future<void>.delayed(const Duration(seconds: 3));
      final lines = await docker.logs(id, tty: details.tty, tail: 10);
      expect(lines.any((l) => l.text == 'out' && !l.stderr), isTrue);
      expect(lines.any((l) => l.text == 'err' && l.stderr), isTrue);

      final cancel = CancelToken();
      final followed = await (await docker.followLogs(
        id,
        tty: false,
        cancelToken: cancel,
        tail: 0,
        timestamps: true,
      ))
          .take(2)
          .toList()
          .timeout(const Duration(seconds: 10));
      cancel.cancel();
      expect(followed.every((l) => l.timestamp != null), isTrue);

      final statsCancel = CancelToken();
      final samples =
          await (await docker.statsStream(id, cancelToken: statsCancel))
              .take(2)
              .toList()
              .timeout(const Duration(seconds: 15));
      statsCancel.cancel();
      expect(samples.last.memoryUsage, greaterThan(0));
      expect(samples.last.pids, greaterThan(0));

      final (titles, rows) = await docker.top(id);
      expect(titles, isNotEmpty);
      expect(rows, isNotEmpty);

      await docker.renameContainer(id, '$name-renamed');
      await docker.pauseContainer(id);
      expect((await docker.inspectContainer(id)).paused, isTrue);
      await docker.unpauseContainer(id);
      await docker.restartContainer(id);

      final recreated = await docker.recreateContainer(id);
      expect(recreated.id, isNot(id));
      expect(recreated.name, '$name-renamed');
      addTearDown(() =>
          _quietly(() => docker.removeContainer(recreated.id, force: true)));

      await docker.stopContainer(recreated.id);
      details = await docker.inspectContainer(recreated.id);
      expect(details.running, isFalse);
      await docker.removeContainer(recreated.id, force: true);
      await expectLater(
        docker.inspectContainer(recreated.id),
        throwsA(isA<AppError>()
            .having((e) => e.kind, 'kind', AppErrorKind.notFound)),
      );
    });

    test('duplicate from inspect produces an equivalent container', () async {
      final containers = await docker.containers();
      final web = containers.firstWhere((c) => c.name == 'web');
      final details = await docker.inspectContainer(web.id);
      final form = ContainerForm.fromDetails(details)
        ..name = 'web-copy-$_suffix'
        ..ports = [];
      final id =
          await docker.createContainer(form.toCreateBody(), name: form.name);
      addTearDown(() => docker.removeContainer(id, force: true));
      final copy = await docker.inspectContainer(id);
      expect(copy.image, details.image);
      expect(copy.mounts.map((m) => m.destination),
          details.mounts.map((m) => m.destination));
      expect(copy.restartPolicy, details.restartPolicy);
    });

    group('edit in place', () {
      late String name;
      late ContainerDetails original;

      setUp(() async {
        name = 'it-edit-$_suffix';
        final octet = 16 + DateTime.now().second;
        final front = await docker.createNetwork(
            name: '$name-front', subnet: '10.77.$octet.0/24');
        final back = await docker.createNetwork(name: '$name-back');
        final id = await docker.createContainer({
          'Image': 'alpine:3.20',
          'Cmd': ['sh', '-c', 'echo "it\'s up" > /anon/f; exec sleep 600'],
          'Env': ['A=1', 'MULTI=one\ntwo'],
          'Labels': {
            'com.docker.compose.project': 'it-project',
            'team': 'ops',
          },
          'Volumes': {'/anon': <String, dynamic>{}},
          'StopTimeout': 1,
          'Healthcheck': {
            'Test': ['CMD', 'true'],
            'Interval': 1000000000,
          },
          'HostConfig': {
            'NetworkMode': '$name-front',
            'PortBindings': {
              '80/tcp': [
                {'HostIp': '127.0.0.1', 'HostPort': '18099'},
              ],
            },
            'Devices': [
              {
                'PathOnHost': '/dev/null',
                'PathInContainer': '/dev/it-null',
                'CgroupPermissions': 'rwm',
              },
            ],
            'CapAdd': ['NET_ADMIN'],
            'Dns': ['1.1.1.1'],
            'ExtraHosts': ['nas:192.0.2.7'],
            'Tmpfs': {'/scratch': 'size=1m'},
            'ShmSize': 33554432,
            'Sysctls': {'net.core.somaxconn': '1024'},
            'LogConfig': {
              'Type': 'json-file',
              'Config': {'max-size': '1m'},
            },
            'RestartPolicy': {'Name': 'on-failure', 'MaximumRetryCount': 2},
            'Memory': 64 * 1024 * 1024,
            'NanoCpus': 125000000,
          },
          'NetworkingConfig': {
            'EndpointsConfig': {
              '$name-front': {
                'Aliases': ['front-alias'],
                'IPAMConfig': {'IPv4Address': '10.77.$octet.9'},
              },
            },
          },
        }, name: name);
        await docker.connectNetwork(back, id, endpoint: {
          'Aliases': ['back-alias'],
        });
        await docker.startContainer(id);
        original = await docker.inspectContainer(id);
        addTearDown(() async {
          for (final c in await docker.containers()) {
            if (c.name.startsWith(name)) {
              await _quietly(() => docker.removeContainer(c.id, force: true));
            }
          }
          await _quietly(() => docker.removeNetwork(front));
          await _quietly(() => docker.removeNetwork(back));
        });
      });

      void expectSameSettings(ContainerDetails copy) {
        for (final key in [
          'Devices',
          'CapAdd',
          'Dns',
          'ExtraHosts',
          'Tmpfs',
          'ShmSize',
          'Sysctls',
          'LogConfig',
          'RestartPolicy',
          'PortBindings',
          'Memory',
          'MemorySwap',
          'NanoCpus',
          'NetworkMode',
        ]) {
          expect(copy.hostConfig[key], original.hostConfig[key], reason: key);
        }
        for (final key in ['Cmd', 'Labels', 'Healthcheck', 'StopTimeout']) {
          expect(copy.config[key], original.config[key], reason: key);
        }
        Map<String, dynamic> networks(ContainerDetails c) =>
            asMap(asMap(c.raw['NetworkSettings'])['Networks']);
        expect(networks(copy).keys, unorderedEquals(networks(original).keys));
        for (final network in networks(original).keys) {
          final before = asMap(networks(original)[network]);
          final after = asMap(networks(copy)[network]);
          expect(after['Aliases'], before['Aliases'], reason: network);
          expect(after['IPAMConfig'], before['IPAMConfig'], reason: network);
        }
        String? anonymous(ContainerDetails c) =>
            c.mounts.firstWhere((m) => m.destination == '/anon').name;
        expect(anonymous(copy), anonymous(original));
      }

      test('keeps everything the form does not show', () async {
        final form = ContainerForm.fromDetails(original);
        form.env = [...form.env, 'B=2'];
        final deployed =
            await ContainerDeployer(docker).deploy(form, source: original);
        final copy = await docker.inspectContainer(deployed.id);
        expect(copy.name, name);
        expect(copy.running, isTrue);
        expect(copy.env, containsAll(['A=1', 'B=2', 'MULTI=one\ntwo']));
        expectSameSettings(copy);
        final names = (await docker.containers()).map((c) => c.name);
        expect(names.where((n) => n.startsWith(name)), [name]);
      });

      test('restores the original when the new one can\'t start', () async {
        final form = ContainerForm.fromDetails(original)
          ..command = '/does/not/exist';
        await expectLater(
          ContainerDeployer(docker).deploy(form, source: original),
          throwsA(isA<AppError>().having(
              (e) => e.message, 'message', contains('back and running'))),
        );
        final after = await docker.inspectContainer(original.id);
        expect(after.name, name);
        expect(after.running, isTrue);
        expectSameSettings(after);
        final names = (await docker.containers()).map((c) => c.name);
        expect(names.where((n) => n.startsWith(name)), [name]);
      });

      test('restores the original when the new one ends at once', () async {
        final form = ContainerForm.fromDetails(original)..command = 'false';
        await expectLater(
          ContainerDeployer(docker).deploy(form, source: original),
          throwsA(isA<AppError>()),
        );
        final after = await docker.inspectContainer(original.id);
        expect(after.name, name);
        expect(after.running, isTrue);
      });

      test('the updater pulls, recreates and reports progress', () async {
        final statuses = <String>[];
        final id = await ContainerUpdater(docker).recreate(
          original.id,
          pullImage: true,
          onStatus: statuses.add,
        );
        final copy = await docker.inspectContainer(id);
        expect(copy.name, name);
        expect(copy.running, isTrue);
        expect(statuses.first, contains('Pulling alpine:3.20'));
        expect(statuses.last, contains('Recreating'));
      });
    });

    test('a stack keeps its saved prune option', () async {
      const file = 'services:\n  app:\n    image: alpine:3.20\n'
          '    command: sleep 3600\n';
      var stack = await api.createComposeStack(
        environmentId: docker.environmentId,
        name: 'it-prune-$_suffix',
        composeFile: file,
      );
      addTearDown(() => _quietly(() =>
          api.deleteStack(stack.id, environmentId: docker.environmentId)));
      stack = await _settled(api, stack.id);
      expect(stack.prune, isFalse);
      await api.updateStack(
        stack.id,
        environmentId: docker.environmentId,
        composeFile: file,
        env: const [],
        prune: true,
      );
      expect((await _settled(api, stack.id)).prune, isTrue);
    });

    test('console over the exec WebSocket (JWT and access token)', () async {
      final containers = await docker.containers();
      final shell = containers.firstWhere((c) => c.name == 'tty-shell');

      Future<String> run(Map<String, String> headers) async {
        final execId = await docker.createExec(shell.id, command: ['sh']);
        final socket = await ExecSocket.connect(
          ExecSocket.buildUri(
            session.baseUrl,
            environmentId: docker.environmentId,
            id: execId,
          ),
          headers: headers,
          allowBadCertificate: true,
        );
        final output = StringBuffer();
        final done = Completer<void>();
        socket.output.listen(output.write, onDone: done.complete);
        await docker.resizeExec(execId, rows: 30, cols: 100);
        socket.send('echo hi-\$((40+2))\n');
        socket.send('exit\n');
        await done.future.timeout(const Duration(seconds: 10));
        return output.toString();
      }

      expect(await run(await session.authHeaders()), contains('hi-42'));

      final me = await api.me();
      final key = await api.createApiKey(
        me.id,
        description: 'it-$_suffix',
        password: _password,
      );
      final keys = await api.apiKeys(me.id);
      final created = keys.firstWhere((k) => k.description == 'it-$_suffix');
      addTearDown(() => api.deleteApiKey(me.id, created.id));
      expect(await run({'X-API-Key': key}), contains('hi-42'));

      final tokenSession = PortainerSession(
        baseUrl: session.baseUrl,
        mode: AuthMode.token,
        username: '',
        secret: key,
        allowBadCertificate: true,
      );
      final tokenApi = PortainerApi(createDio(tokenSession));
      expect((await tokenApi.me()).username, _user);
    });

    test('compose stack deploy, update, stop/start and delete', () async {
      final name = 'it-stack-$_suffix';
      var stack = await api.createComposeStack(
        environmentId: docker.environmentId,
        name: name,
        composeFile: 'services:\n  app:\n    image: alpine:3.20\n'
            '    command: sleep 3600\n    environment:\n      - A=\${A}\n',
        env: const [EnvVar('A', 'one')],
      );
      addTearDown(() => _quietly(() =>
          api.deleteStack(stack.id, environmentId: docker.environmentId)));
      stack = await _settled(api, stack.id);
      expect(stack.isActive, isTrue, reason: stack.lastError);
      expect(await api.stackFile(stack.id), contains('sleep 3600'));

      stack = await api.updateStack(
        stack.id,
        environmentId: docker.environmentId,
        composeFile: await api.stackFile(stack.id),
        env: const [EnvVar('A', 'two')],
      );
      stack = await _settled(api, stack.id);
      final containers = await docker.containers();
      final app = containers.firstWhere((c) => c.composeProject == name);
      final details = await docker.inspectContainer(app.id);
      expect(details.env, contains('A=two'));

      await api.stopStack(stack.id, environmentId: docker.environmentId);
      expect((await api.stack(stack.id)).isActive, isFalse);
      await api.startStack(stack.id, environmentId: docker.environmentId);
      expect((await api.stack(stack.id)).isActive, isTrue);
      await api.deleteStack(stack.id, environmentId: docker.environmentId);
      final left = await docker.containers();
      expect(left.where((c) => c.composeProject == name), isEmpty);
    });

    test('image pull with progress, tag and remove', () async {
      final events = await docker
          .pullImage('busybox:1.36', cancelToken: CancelToken())
          .toList();
      expect(events.last.done, isTrue);
      expect(events.any((e) => e.error != null), isFalse);
      final image = (await docker.images())
          .firstWhere((i) => i.repoTags.contains('busybox:1.36'));
      await docker.tagImage(image.id, repo: 'it-tag', tag: _suffix);
      final details = await docker.inspectImage(image.id);
      expect(details.repoTags, contains('it-tag:$_suffix'));
      expect(details.history, isNotEmpty);
      await docker.removeImage('it-tag:$_suffix');
      await docker.removeImage(image.id, force: true);
      await docker.pruneImages();

      final failed = await docker
          .pullImage('does-not-exist-$_suffix/nope', cancelToken: CancelToken())
          .toList()
          .catchError((Object e) => [
                PullProgress(status: '', layers: const {}, error: '$e'),
              ]);
      expect(failed.last.error, isNotNull);
    });

    test('image update: detect, recreate with pull, up to date', () async {
      // An old busybox under a newer tag stands in for "the registry moved on".
      const reference = 'busybox:1.37';
      for (final ref in ['busybox:1.36', reference]) {
        final events =
            await docker.pullImage(ref, cancelToken: CancelToken()).toList();
        expect(events.last.done, isTrue, reason: ref);
      }
      var images = await docker.images();
      final old = images.firstWhere((i) => i.repoTags.contains('busybox:1.36'));
      await docker.tagImage(old.id, repo: 'busybox', tag: '1.37');

      final name = 'it-update-$_suffix';
      final id = await docker.createContainer(
        {
          'Image': reference,
          'Cmd': ['sleep', '600'],
        },
        name: name,
      );
      addTearDown(
          () => _quietly(() => docker.removeContainer(id, force: true)));
      await docker.startContainer(id);

      final remote = RegistryDigest(
        digest: await docker.registryDigest(reference),
        checkedAt: DateTime.now(),
      );
      ImageUpdate? statusOf(String imageId) => evaluateImageUpdate(
            reference: reference,
            localDigests: images.firstWhere((i) => i.id == imageId).repoDigests,
            remote: remote,
          );
      final before = await docker.inspectContainer(id);
      expect(statusOf(before.imageId)?.state, ImageUpdateState.available);

      final updated = await docker.recreateContainer(id, pullImage: true);
      addTearDown(() =>
          _quietly(() => docker.removeContainer(updated.id, force: true)));
      images = await docker.images();
      final after = await docker.inspectContainer(updated.id);
      expect(after.name, name);
      expect(after.imageId, isNot(before.imageId));
      expect(statusOf(after.imageId)?.state, ImageUpdateState.upToDate);

      final pinned = evaluateImageUpdate(
        reference: 'busybox@${remote.digest}',
        localDigests: const ['busybox@sha256:x'],
        remote: null,
      );
      expect(pinned?.state, ImageUpdateState.pinned);
      await expectLater(
        docker.registryDigest('ghcr.io/does-not-exist-$_suffix/nope:1'),
        throwsA(isA<AppError>()),
      );
    });

    test('volumes and networks', () async {
      final volume = await docker.createVolume(name: 'it-vol-$_suffix');
      expect(volume.name, 'it-vol-$_suffix');
      expect(
          (await docker.volumes()).map((v) => v.name), contains(volume.name));
      await docker.removeVolume(volume.name);

      final networkId = await docker.createNetwork(
        name: 'it-net-$_suffix',
        subnet: '172.31.${DateTime.now().second}.0/24',
      );
      final containers = await docker.containers();
      final ticker = containers.firstWhere((c) => c.name == 'ticker');
      await docker.connectNetwork(networkId, ticker.id);
      var network = await docker.inspectNetwork(networkId);
      expect(network.containers.map((c) => c.containerId), contains(ticker.id));
      expect(network.subnets, isNotEmpty);
      await docker.disconnectNetwork(networkId, ticker.id);
      network = await docker.inspectNetwork(networkId);
      expect(network.containers, isEmpty);
      await docker.removeNetwork(networkId);
    });

    test('templates, registries, users and settings', () async {
      final templates = await api.appTemplates();
      expect(templates, isNotEmpty);
      final stackTemplate = templates.firstWhere((t) => t.isComposeStack);
      expect(await api.appTemplateFile(stackTemplate.id), contains('services'));

      await api.createRegistry(
        name: 'it-reg-$_suffix',
        type: 3,
        url: 'it-$_suffix.registry.example.com',
        username: 'u',
        password: 'p',
      );
      final registry = (await api.registries())
          .firstWhere((r) => r.name == 'it-reg-$_suffix');
      expect(registry.authentication, isTrue);
      await api.deleteRegistry(registry.id);

      await api.createUser(
        username: 'it-user-$_suffix',
        password: 'it-password-123',
        admin: false,
      );
      final user = (await api.users())
          .firstWhere((u) => u.username == 'it-user-$_suffix');
      await api.updateUserRole(user.id, admin: true);
      expect(
        (await api.users()).firstWhere((u) => u.id == user.id).isAdmin,
        isTrue,
      );
      await api.deleteUser(user.id);

      final settings = await api.settings();
      expect(settings['SnapshotInterval'], isNotNull);
      final backup = await api.backup();
      expect(backup.length, greaterThan(100));
      expect(backup.sublist(0, 2), [0x1f, 0x8b], reason: 'gzip magic');
    });
  }, skip: skip);
}
