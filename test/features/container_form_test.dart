import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/containers/container_form.dart';

void main() {
  group('parsePort', () {
    test('accepts the docker run forms', () {
      expect(ContainerForm.parsePort('80'), ('80/tcp', '', ''));
      expect(ContainerForm.parsePort('8080:80'), ('80/tcp', '', '8080'));
      expect(ContainerForm.parsePort('53:53/udp'), ('53/udp', '', '53'));
      expect(ContainerForm.parsePort('127.0.0.1:5432:5432'),
          ('5432/tcp', '127.0.0.1', '5432'));
      expect(ContainerForm.parsePort(':80'), ('80/tcp', '', ''));
    });

    test('rejects nonsense', () {
      for (final bad in ['', 'abc', '99999:80', '80/xyz', '1:2:3:4', '8080:']) {
        expect(ContainerForm.parsePort(bad), isNull, reason: bad);
      }
    });
  });

  group('parseVolume', () {
    test('named volumes and binds', () {
      expect(ContainerForm.parseVolume('data:/var/lib/x'),
          ('data', '/var/lib/x', false, false));
      expect(ContainerForm.parseVolume('/srv/conf:/etc/app:ro'),
          ('/srv/conf', '/etc/app', true, true));
      expect(ContainerForm.parseVolume('./rel:/x:rw'),
          ('./rel', '/x', false, true));
    });

    test('rejects relative targets and bad modes', () {
      expect(ContainerForm.parseVolume('data:relative'), isNull);
      expect(ContainerForm.parseVolume('data'), isNull);
      expect(ContainerForm.parseVolume('data:/x:zz'), isNull);
    });
  });

  test('splitCommand honours quotes', () {
    expect(ContainerForm.splitCommand('sh -c "echo hi there"'),
        ['sh', '-c', 'echo hi there']);
    expect(ContainerForm.splitCommand("  a  'b c'  "), ['a', 'b c']);
    expect(ContainerForm.splitCommand('x ""'), ['x', '']);
    expect(ContainerForm.splitCommand(''), isEmpty);
  });

  test('toCreateBody builds the Engine payload', () {
    final form = ContainerForm(
      image: 'nginx:alpine',
      ports: ['8080:80', '443', '127.0.0.1:53:53/udp'],
      env: ['A=1', ''],
      labels: ['team=ops'],
      volumes: ['data:/usr/share/nginx/html', '/etc/tz:/etc/localtime:ro'],
      network: 'sample-net',
      restartPolicy: 'on-failure',
      memoryMb: 256,
      cpus: 0.5,
      command: 'nginx -g "daemon off;"',
    );
    expect(form.validate(), isNull);
    final body = form.toCreateBody();
    final host = body['HostConfig'] as Map<String, dynamic>;
    expect(body['Image'], 'nginx:alpine');
    expect(body['Cmd'], ['nginx', '-g', 'daemon off;']);
    expect(body['Env'], ['A=1']);
    expect(body['Labels'], {'team': 'ops'});
    expect((body['ExposedPorts'] as Map).keys,
        containsAll(['80/tcp', '443/tcp', '53/udp']));
    expect(host['PortBindings'], {
      '80/tcp': [
        {'HostIp': '', 'HostPort': '8080'},
      ],
      '53/udp': [
        {'HostIp': '127.0.0.1', 'HostPort': '53'},
      ],
    });
    expect(host['Binds'],
        ['data:/usr/share/nginx/html', '/etc/tz:/etc/localtime:ro']);
    expect(
        host['RestartPolicy'], {'Name': 'on-failure', 'MaximumRetryCount': 5});
    expect(host['Memory'], 256 * 1024 * 1024);
    expect(host['NanoCpus'], 500000000);
    expect(host['NetworkMode'], 'sample-net');
    expect(body['NetworkingConfig'], {
      'EndpointsConfig': {'sample-net': <String, dynamic>{}},
    });
  });

  test('validate reports the first problem', () {
    expect(ContainerForm().validate(), contains('image'));
    expect(
        ContainerForm(image: 'x', name: '-bad').validate(), contains('Names'));
    expect(ContainerForm(image: 'x', ports: ['nope']).validate(),
        contains('port'));
    expect(ContainerForm(image: 'x', env: ['NOVALUE']).validate(),
        contains('KEY=value'));
  });

  test('fromDetails round-trips an inspected container', () {
    final details = ContainerDetails({
      'Id': 'abc',
      'Name': '/web',
      'Config': {
        'Image': 'nginx:alpine',
        'Env': ['A=1'],
        'Cmd': ['nginx', '-g', 'daemon off;'],
        'Labels': {
          'team': 'ops',
          'com.docker.compose.project': 'demo',
        },
        'Tty': false,
      },
      'HostConfig': {
        'PortBindings': {
          '80/tcp': [
            {'HostIp': '', 'HostPort': '8080'},
          ],
        },
        'RestartPolicy': {'Name': 'unless-stopped'},
        'Memory': 64 * 1024 * 1024,
        'NetworkMode': 'bridge',
      },
      'Mounts': [
        {
          'Type': 'volume',
          'Name': 'data',
          'Source': '/var/lib/docker/volumes/data/_data',
          'Destination': '/data',
          'RW': true,
        },
        {
          'Type': 'bind',
          'Source': '/etc/tz',
          'Destination': '/etc/localtime',
          'RW': false,
        },
      ],
    });
    final form = ContainerForm.fromDetails(details);
    expect(form.name, 'web');
    expect(form.ports, ['8080:80/tcp']);
    expect(form.volumes, ['data:/data', '/etc/tz:/etc/localtime:ro']);
    expect(form.labels, ['team=ops'], reason: 'compose labels are dropped');
    expect(form.command, 'nginx -g "daemon off;"');
    expect(form.restartPolicy, 'unless-stopped');
    expect(form.memoryMb, 64);
    final body = form.toCreateBody();
    expect(body['Cmd'], ['nginx', '-g', 'daemon off;']);
    expect((body['HostConfig'] as Map)['PortBindings'], {
      '80/tcp': [
        {'HostIp': '', 'HostPort': '8080'},
      ],
    });
  });
}
