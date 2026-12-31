import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/containers/container_form.dart';

const _id = '0123456789abcdef0123456789abcdef';

/// A container that uses much of what the form has no field for.
ContainerDetails rich({
  Map<String, dynamic> config = const {},
  Map<String, dynamic> host = const {},
  Map<String, dynamic>? networks,
}) =>
    ContainerDetails({
      'Id': _id,
      'Name': '/app',
      'State': {'Status': 'running', 'Running': true},
      'Config': {
        'Image': 'app:1',
        'Hostname': _id.substring(0, 12),
        'Env': ['A=1', 'PAD=x ', 'CERT=one\ntwo'],
        'Cmd': ['sh', '-c', 'echo "hi" && sleep \'5\''],
        'ExposedPorts': {'80/tcp': {}, '9000/tcp': {}},
        'Volumes': {'/cache': {}},
        'Labels': {
          'team': 'ops',
          'com.docker.compose.project': 'demo',
          'com.docker.compose.service': 'app',
        },
        'Healthcheck': {
          'Test': ['CMD', 'true'],
          'Interval': 30000000000,
        },
        'StopSignal': 'SIGINT',
        'StopTimeout': 90,
        ...config,
      },
      'HostConfig': {
        'Binds': ['/srv/conf:/etc/app:ro,z', 'data:/data'],
        'Mounts': [
          {'Type': 'tmpfs', 'Target': '/run/x'},
        ],
        'PortBindings': {
          '80/tcp': [
            {'HostIp': '', 'HostPort': '8080'},
            {'HostIp': '::1', 'HostPort': '8080'},
          ],
        },
        'RestartPolicy': {'Name': 'on-failure', 'MaximumRetryCount': 3},
        'NetworkMode': 'front',
        'Memory': 100 * 1024 * 1024 + 5,
        'MemorySwap': 2 * (100 * 1024 * 1024 + 5),
        'NanoCpus': 125000000,
        'Devices': [
          {
            'PathOnHost': '/dev/dri',
            'PathInContainer': '/dev/dri',
            'CgroupPermissions': 'rwm',
          },
        ],
        'CapAdd': ['NET_ADMIN'],
        'ExtraHosts': ['nas:192.168.1.2'],
        'Dns': ['1.1.1.1'],
        'ShmSize': 268435456,
        'LogConfig': {
          'Type': 'local',
          'Config': {'max-size': '10m'},
        },
        'Sysctls': {'net.core.somaxconn': '1024'},
        'SecurityOpt': ['no-new-privileges:true'],
        ...host,
      },
      'Mounts': [
        {
          'Type': 'bind',
          'Source': '/srv/conf',
          'Destination': '/etc/app',
          'RW': false,
        },
        {
          'Type': 'volume',
          'Name': 'data',
          'Source': '/var/lib/docker/volumes/data/_data',
          'Destination': '/data',
          'RW': true,
        },
        {
          'Type': 'volume',
          'Name': 'anon123',
          'Source': '/var/lib/docker/volumes/anon123/_data',
          'Destination': '/cache',
          'RW': true,
        },
      ],
      'NetworkSettings': {
        'Networks': networks ??
            {
              'back': {
                'NetworkID': 'net-back',
                'Aliases': ['db-client', _id.substring(0, 12)],
                'IPAMConfig': null,
                'IPAddress': '172.20.0.5',
                'MacAddress': '02:42:ac:14:00:05',
              },
              'front': {
                'NetworkID': 'net-front',
                'Aliases': ['app'],
                'IPAMConfig': {'IPv4Address': '10.5.0.9'},
                'IPAddress': '10.5.0.9',
                'MacAddress': 'aa:bb:cc:dd:ee:ff',
              },
            },
      },
    });

ContainerPlan planOf(
  ContainerDetails source, {
  void Function(ContainerForm form)? edit,
  bool replacing = true,
  ContainerDetails? current,
}) {
  final form = ContainerForm.fromDetails(source);
  edit?.call(form);
  return form.toPlan(source: source, current: current, replacing: replacing);
}

Map<String, dynamic> hostOf(ContainerPlan plan) =>
    plan.body['HostConfig'] as Map<String, dynamic>;

void main() {
  group('replacing without an edit', () {
    final source = rich();
    final plan = planOf(source);

    test('keeps every setting the form does not show', () {
      final host = hostOf(plan);
      for (final key in [
        'Devices',
        'CapAdd',
        'ExtraHosts',
        'Dns',
        'ShmSize',
        'LogConfig',
        'Sysctls',
        'SecurityOpt',
        'RestartPolicy',
        'PortBindings',
        'Memory',
        'MemorySwap',
        'NanoCpus',
      ]) {
        expect(host[key], source.hostConfig[key], reason: key);
      }
      for (final key in [
        'Healthcheck',
        'StopSignal',
        'StopTimeout',
        'Env',
        'Cmd',
        'ExposedPorts',
        'Labels',
      ]) {
        expect(plan.body[key], source.config[key], reason: key);
      }
    });

    test('keeps mounts with their options and reattaches anonymous volumes',
        () {
      final host = hostOf(plan);
      expect(host['Binds'],
          ['/srv/conf:/etc/app:ro,z', 'data:/data', 'anon123:/cache']);
      expect(host['Mounts'], [
        {'Type': 'tmpfs', 'Target': '/run/x'},
      ]);
    });

    test('keeps networks, aliases, static IP and a chosen MAC', () {
      expect(hostOf(plan)['NetworkMode'], 'front');
      expect(plan.body['NetworkingConfig'], {
        'EndpointsConfig': {
          'front': {
            'Aliases': ['app'],
            'IPAMConfig': {'IPv4Address': '10.5.0.9'},
            'MacAddress': 'aa:bb:cc:dd:ee:ff',
          },
        },
      });
      expect(plan.networks.single.reference, 'net-back');
      expect(
          plan.networks.single.endpoint,
          {
            'Aliases': ['db-client'],
          },
          reason: 'the own short id and a MAC made from the IP are not config');
    });

    test('drops the hostname only when it is the old id', () {
      expect(plan.body.containsKey('Hostname'), isFalse);
      final named = planOf(rich(config: {'Hostname': 'box'}));
      expect(named.body['Hostname'], 'box');
    });

    test('does not change the inspected data', () {
      expect(source.hostConfig['Binds'], hasLength(2));
      expect(source.config['Hostname'], _id.substring(0, 12));
    });
  });

  test('a copy under another name gives up what must be unique', () {
    final plan = planOf(rich(), replacing: false);
    expect(plan.body['Labels'], {'team': 'ops'});
    expect(plan.body['NetworkingConfig'], {
      'EndpointsConfig': {'front': <String, dynamic>{}},
    });
    expect(plan.networks.single.name, 'back');
    expect(plan.networks.single.endpoint, isEmpty);
    expect(hostOf(plan)['Devices'], isNotEmpty);
  });

  group('edits', () {
    test('of one line leave the other lines exact', () {
      final plan = planOf(rich(), edit: (form) {
        form
          ..env = ['A=2', 'PAD=x']
          ..ports = [form.ports[1], '9443:443']
          ..volumes = [form.volumes[0], '/new:/data']
          ..labels = ['team=ops', 'new=1'];
      });
      final host = hostOf(plan);
      expect(plan.body['Env'], ['A=2', 'PAD=x ', 'CERT=one\ntwo']);
      expect(host['PortBindings'], {
        '80/tcp': [
          {'HostIp': '::1', 'HostPort': '8080'},
        ],
        '443/tcp': [
          {'HostIp': '', 'HostPort': '9443'},
        ],
      });
      expect((plan.body['ExposedPorts'] as Map).keys,
          ['80/tcp', '9000/tcp', '443/tcp']);
      expect(host['Binds'], ['/srv/conf:/etc/app:ro,z', '/new:/data']);
      expect(plan.body['Volumes'], isEmpty, reason: '/cache was removed');
      expect(plan.body['Labels'], {
        'com.docker.compose.project': 'demo',
        'com.docker.compose.service': 'app',
        'team': 'ops',
        'new': '1',
      });
      expect(host['Devices'], isNotEmpty);
    });

    test('unchanged lines the parsers do not know pass validation', () {
      final source = rich();
      final original = ContainerForm.fromDetails(source);
      final form = ContainerForm.fromDetails(source);
      expect(form.validate(), contains('::1'));
      expect(form.validate(original: original), isNull);
      form.ports = [...form.ports, 'nope'];
      expect(form.validate(original: original), contains('nope'));
    });

    test('of the command quote and split back unchanged', () {
      final form = ContainerForm.fromDetails(rich());
      expect(ContainerForm.splitCommand(form.command),
          ['sh', '-c', 'echo "hi" && sleep \'5\'']);
      final plan = planOf(rich(), edit: (f) => f.command = 'sleep 9');
      expect(plan.body['Cmd'], ['sleep', '9']);
    });

    test('clearing a field falls back to the image', () {
      final plan = planOf(rich(config: {'WorkingDir': '/w'}),
          edit: (form) => form.workingDir = '');
      expect(plan.body.containsKey('WorkingDir'), isFalse);
    });

    test('of memory keep swap valid', () {
      final auto = hostOf(planOf(rich(), edit: (f) => f.memoryMb = 500));
      expect(auto['Memory'], 500 * 1024 * 1024);
      expect(auto.containsKey('MemorySwap'), isFalse);

      const mb = 1024 * 1024;
      final own = hostOf(planOf(
        rich(host: {'Memory': 100 * mb, 'MemorySwap': 150 * mb}),
        edit: (f) => f.memoryMb = 200,
      ));
      expect(own['MemorySwap'], 250 * mb);
      final none = hostOf(planOf(rich(), edit: (f) => f.memoryMb = 0));
      expect(none['Memory'], 0);
      expect(none.containsKey('MemorySwap'), isFalse);
    });

    test('of CPUs drop the other kind of limit', () {
      final host = hostOf(planOf(
        rich(host: {'NanoCpus': 0, 'CpuQuota': 50000, 'CpuPeriod': 100000}),
        edit: (f) => f.cpus = 2,
      ));
      expect(host['NanoCpus'], 2000000000);
      expect(host.containsKey('CpuQuota'), isFalse);
    });

    test('settings changed elsewhere meanwhile are kept', () {
      final plan = planOf(
        rich(),
        current: rich(host: {'Memory': 7, 'MemorySwap': 14}),
        edit: (f) => f.user = '1000',
      );
      expect(hostOf(plan)['Memory'], 7);
      expect(plan.body['User'], '1000');
    });
  });

  group('changing the network', () {
    test('to a new one moves the aliases, not the address', () {
      final plan = planOf(rich(), edit: (f) => f.network = 'other');
      expect(hostOf(plan)['NetworkMode'], 'other');
      expect(plan.body['NetworkingConfig'], {
        'EndpointsConfig': {
          'other': {
            'Aliases': ['app'],
          },
        },
      });
      expect(plan.networks.map((n) => n.name), ['back']);
    });

    test('to one it is already on does not connect twice', () {
      final plan = planOf(rich(), edit: (f) => f.network = 'back');
      expect((plan.body['NetworkingConfig'] as Map)['EndpointsConfig'], {
        'back': {
          'Aliases': ['db-client'],
        },
      });
      expect(plan.networks, isEmpty);
    });

    test('to host leaves no endpoints', () {
      final plan = planOf(rich(), edit: (f) => f.network = 'host');
      expect(plan.body.containsKey('NetworkingConfig'), isFalse);
      expect(plan.networks, isEmpty);
    });
  });

  test('sharing another container\'s network sends nothing Docker refuses', () {
    final plan = planOf(rich(
      config: {'Hostname': 'gateway'},
      host: {'NetworkMode': 'container:abc', 'PortBindings': {}},
      networks: {},
    ));
    expect(hostOf(plan)['NetworkMode'], 'container:abc');
    expect(plan.body.containsKey('Hostname'), isFalse);
    expect(plan.body.containsKey('ExposedPorts'), isFalse);
  });

  test('keptSettings names what the form has no field for', () {
    final kept = ContainerForm.keptSettings(rich(), replacing: true);
    expect(kept, containsAll(['networks back', 'devices', 'health check']));
    expect(kept, contains('membership of stack demo'));
    expect(ContainerForm.keptSettings(rich(), replacing: false),
        isNot(contains('membership of stack demo')));
  });
}
