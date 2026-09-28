import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/api/docker_api.dart';
import 'package:ptmanager/data/models/models.dart';

void main() {
  group('StatsSample', () {
    test('computes CPU like docker stats', () {
      final sample = StatsSample.fromJson({
        'read': '2026-09-28T10:00:01Z',
        'cpu_stats': {
          'cpu_usage': {'total_usage': 300000000},
          'system_cpu_usage': 20000000000,
          'online_cpus': 4,
        },
        'precpu_stats': {
          'cpu_usage': {'total_usage': 100000000},
          'system_cpu_usage': 18000000000,
        },
        'memory_stats': {
          'usage': 150 * 1024 * 1024,
          'limit': 1024 * 1024 * 1024,
          'stats': {'inactive_file': 50 * 1024 * 1024},
        },
        'networks': {
          'eth0': {'rx_bytes': 1000, 'tx_bytes': 500},
          'eth1': {'rx_bytes': 24, 'tx_bytes': 12},
        },
        'blkio_stats': {
          'io_service_bytes_recursive': [
            {'op': 'read', 'value': 4096},
            {'op': 'write', 'value': 8192},
          ],
        },
        'pids_stats': {'current': 7},
      });
      // 0.2e9 / 2e9 * 4 * 100 = 40 %
      expect(sample.cpuPercent, closeTo(40, 0.001));
      expect(sample.memoryUsage, 100 * 1024 * 1024);
      expect(sample.memoryPercent, closeTo(9.765625, 0.0001));
      expect(sample.networkRx, 1024);
      expect(sample.networkTx, 512);
      expect(sample.blockRead, 4096);
      expect(sample.blockWrite, 8192);
      expect(sample.pids, 7);
    });

    test('first sample without precpu is 0 %, and cgroup v1 cache is used', () {
      final sample = StatsSample.fromJson({
        'cpu_stats': {
          'cpu_usage': {
            'total_usage': 5,
            'percpu_usage': [1, 2]
          },
          'system_cpu_usage': 10,
        },
        'precpu_stats': {},
        'memory_stats': {
          'usage': 300,
          'limit': 1000,
          'stats': {'cache': 100},
        },
      });
      expect(sample.cpuPercent, 0);
      expect(sample.memoryUsage, 200);
    });
  });

  group('ContainerSummary', () {
    ContainerSummary summary(String state, String status,
            {String image = 'nginx'}) =>
        ContainerSummary.fromJson({
          'Id': 'abc123def4567890',
          'Names': ['/web'],
          'Image': image,
          'State': state,
          'Status': status,
          'Labels': {'com.docker.compose.project': 'demo'},
          'Ports': [
            {
              'PrivatePort': 80,
              'PublicPort': 8080,
              'Type': 'tcp',
              'IP': '0.0.0.0'
            },
            {'PrivatePort': 80, 'PublicPort': 8080, 'Type': 'tcp', 'IP': '::'},
            {'PrivatePort': 443, 'Type': 'tcp'},
          ],
        });

    test('parses health from the status text', () {
      expect(summary('running', 'Up 3 hours (healthy)').health, 'healthy');
      expect(summary('running', 'Up 1 second (health: starting)').health,
          'starting');
      expect(
          summary('running', 'Up 2 minutes (unhealthy)').health, 'unhealthy');
      expect(summary('running', 'Up 2 minutes').health, isNull);
    });

    test('name, stack and published ports', () {
      final c = summary('running', 'Up');
      expect(c.name, 'web');
      expect(c.composeProject, 'demo');
      expect(c.publishedPorts.map((p) => p.label), ['8080:80/tcp']);
    });

    test('recognises Portainer itself', () {
      expect(
        summary('running', 'Up', image: 'portainer/portainer-ce:latest')
            .isPortainer,
        isTrue,
      );
      expect(summary('running', 'Up').isPortainer, isFalse);
    });
  });

  group('PortainerStack', () {
    test('status, error message and git', () {
      final stack = PortainerStack.fromJson({
        'Id': 2,
        'Name': 'gitdemo',
        'Type': 2,
        'EndpointId': 1,
        'Status': 4,
        'Env': [
          {'name': 'A', 'value': 'b'},
        ],
        'GitConfig': {
          'URL': 'https://github.com/portainer/templates',
          'ReferenceName': 'refs/heads/master',
          'ConfigFilePath': 'stacks/x/docker-compose.yml',
          'Authentication': null,
        },
        'AutoUpdate': {'Webhook': '1111-2222'},
        'DeploymentStatus': [
          {'Status': 3, 'Time': 1790592762},
          {'Status': 4, 'Time': 1790592762, 'Message': 'failed to deploy'},
        ],
      });
      expect(stack.isError, isTrue);
      expect(stack.statusLabel, 'Error');
      expect(stack.lastError, 'failed to deploy');
      expect(stack.isGit, isTrue);
      expect(stack.gitConfig!.hasAuthentication, isFalse);
      expect(stack.webhookId, '1111-2222');
      expect(stack.env.single.name, 'A');
    });
  });

  test('EnvVar parses .env lines', () {
    final vars = EnvVar.parseLines('''
# comment
A=1
B = two words
C=x=y

D
''');
    expect(vars.map((v) => v.name), ['A', 'B', 'C', 'D']);
    expect(vars.map((v) => v.value), ['1', ' two words', 'x=y', '']);
    expect(EnvVar.toLines(vars.take(2).toList()), 'A=1\nB= two words');
  });

  test('splitImageReference', () {
    expect(splitImageReference('nginx'), ('nginx', 'latest'));
    expect(splitImageReference('nginx:alpine'), ('nginx', 'alpine'));
    expect(splitImageReference('registry:5000/team/app'),
        ('registry:5000/team/app', 'latest'));
    expect(splitImageReference('registry:5000/team/app:1.2'),
        ('registry:5000/team/app', '1.2'));
    expect(splitImageReference('nginx@sha256:abc'), ('nginx', 'sha256:abc'));
  });

  test('PullProgress fraction sums layers', () {
    const progress = PullProgress(
      status: 'x',
      layers: {'a': (50, 100), 'b': (150, 300), 'c': (0, 0)},
    );
    expect(progress.fraction, closeTo(0.5, 0.0001));
    expect(const PullProgress(status: 'x', layers: {}).fraction, isNull);
  });

  test('Environment support and labels', () {
    Environment env(int type, {bool swarm = false}) => Environment.fromJson({
          'Id': 1,
          'Name': 'e',
          'Type': type,
          'URL': 'unix:///var/run/docker.sock',
          'Status': 1,
          'Snapshots': [
            {'Swarm': swarm, 'DockerVersion': '27.5.1'},
          ],
        });
    expect(env(1).isSupported, isTrue);
    expect(env(1).typeLabel, 'Docker (local socket)');
    expect(env(2).isSupported, isTrue);
    expect(env(1, swarm: true).isSupported, isFalse);
    expect(env(6).isSupported, isFalse);
    expect(env(6).unsupportedReason, contains('Kubernetes'));
  });

  test('DockerEvent uses nanosecond time when present', () {
    final event = DockerEvent.fromJson({
      'Type': 'container',
      'Action': 'start',
      'Actor': {
        'ID': 'abc',
        'Attributes': {'name': 'web', 'image': 'nginx'},
      },
      'time': 1790592000,
      'timeNano': 1790592000123456789,
    });
    expect(event.actorName, 'web');
    expect(event.time.millisecondsSinceEpoch, 1790592000123);
  });
}
