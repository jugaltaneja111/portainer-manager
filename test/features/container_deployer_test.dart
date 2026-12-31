import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/data/models/models.dart';
import 'package:ptmanager/features/containers/container_deployer.dart';
import 'package:ptmanager/features/containers/container_form.dart';

import '../support/fake_engine.dart';
import '../support/stub_adapter.dart';

Map<String, dynamic> _web({bool autoRemove = false, bool running = true}) => {
      'Id': 'old',
      'Name': '/web',
      'State': {
        'Status': running ? 'running' : 'exited',
        'Running': running,
      },
      'Config': {
        'Image': 'nginx:alpine',
        'Healthcheck': {
          'Test': ['CMD', 'true'],
        },
      },
      'HostConfig': {
        'NetworkMode': 'front',
        'AutoRemove': autoRemove,
        'Devices': [
          {'PathOnHost': '/dev/dri'},
        ],
      },
      'NetworkSettings': {
        'Networks': {
          'front': {'NetworkID': 'n1'},
          'back': {'NetworkID': 'n2'},
        },
      },
    };

void main() {
  late FakeEngine engine;
  late ContainerDetails source;
  late ContainerForm form;

  void setUpWith(Map<String, dynamic> container) {
    engine = FakeEngine()..containers['old'] = container;
    source = ContainerDetails(Map.of(container));
    form = ContainerForm.fromDetails(source);
  }

  setUp(() => setUpWith(_web()));

  Future<DeployedContainer> deploy() =>
      ContainerDeployer(engine.docker, settle: Duration.zero)
          .deploy(form, source: source);

  Future<AppError> failure() async {
    try {
      await deploy();
    } on AppError catch (error) {
      return error;
    }
    fail('the deploy should have failed');
  }

  void expectOriginalBack() {
    expect(engine.containers.keys, ['old']);
    expect(engine.named('web')!['Id'], 'old');
    expect((engine.named('web')!['State'] as Map)['Running'], isTrue);
  }

  test('creates before it stops, and removes the original last', () async {
    form.env = ['A=1'];
    final deployed = await deploy();
    expect(engine.containers.keys, [deployed.id]);
    final created = engine.named('web')!;
    expect((created['HostConfig'] as Map)['Devices'], isNotEmpty);
    expect((created['Config'] as Map)['Healthcheck'], isNotNull);
    expect((created['Config'] as Map)['Env'], ['A=1']);
    expect(engine.calls, [
      'GET /containers/old/json',
      'POST /containers/old/rename',
      'POST /containers/create',
      'POST /networks/n2/connect',
      'POST /containers/old/stop',
      'POST /containers/new1/start',
      'GET /containers/new1/json',
      'DELETE /containers/old',
    ]);
  });

  test('a refused create leaves the original running all along', () async {
    engine.intercept = (call, _) => call == 'POST /containers/create'
        ? errorBody(400, message: 'invalid port')
        : null;
    final error = await failure();
    expect(error.message, contains('invalid port'));
    expect(error.message, contains('unchanged'));
    expectOriginalBack();
    expect(engine.calls, isNot(contains('POST /containers/old/stop')));
  });

  test('a create whose answer got lost is cleaned up too', () async {
    var first = true;
    engine.intercept = (call, options) {
      if (call != 'POST /containers/create' || !first) return null;
      first = false;
      engine.containers['ghost'] = {
        'Id': 'ghost',
        'Name': '/web',
        'State': {'Status': 'created', 'Running': false},
      };
      return errorBody(524, message: '');
    };
    await failure();
    expectOriginalBack();
  });

  test('a lost answer to the very first step is undone as well', () async {
    var first = true;
    engine.intercept = (call, _) {
      if (call != 'POST /containers/old/rename' || !first) return null;
      first = false;
      engine.containers['old']!['Name'] = '/web-old-1';
      return errorBody(524, message: '');
    };
    await failure();
    expectOriginalBack();
  });

  test('a failed start brings the original back', () async {
    engine.intercept = (call, _) => call == 'POST /containers/new1/start'
        ? errorBody(500, message: 'port is already allocated')
        : null;
    final error = await failure();
    expect(error.message, contains('port is already allocated'));
    expect(error.message, contains('back and running'));
    expectOriginalBack();
  });

  test('a container that ends right after starting counts as failed', () async {
    engine.stateAfterStart = (id) => id == 'old'
        ? {'Status': 'running', 'Running': true}
        : {'Status': 'exited', 'Running': false, 'ExitCode': 127};
    final error = await failure();
    expect(error.message, contains('exit code 127'));
    expectOriginalBack();
  });

  test('a network that can\'t be connected brings the original back', () async {
    engine.intercept = (call, _) => call == 'POST /networks/n2/connect'
        ? errorBody(404, message: 'network n2 not found')
        : null;
    await failure();
    expectOriginalBack();
  });

  test('when even the restore fails, it says where the original is', () async {
    engine.intercept = (call, _) =>
        call.endsWith('/start') ? errorBody(500, message: 'daemon down') : null;
    final error = await failure();
    expect(error.message, contains('still there as web'));
    expect(engine.containers.keys, ['old']);
  });

  test('a stopped original stays stopped', () async {
    setUpWith(_web(running: false));
    engine.intercept = (call, _) => call == 'POST /containers/new1/start'
        ? errorBody(500, message: 'no')
        : null;
    await failure();
    expect((engine.named('web')!['State'] as Map)['Running'], isFalse);
    expect(engine.calls, isNot(contains('POST /containers/old/start')));
  });

  test('an original that removes itself on stop is created again', () async {
    setUpWith(_web(autoRemove: true));
    engine.intercept = (call, _) => call == 'POST /containers/new1/start'
        ? errorBody(500, message: 'no')
        : null;
    final error = await failure();
    expect(error.message, contains('created again'));
    final again = engine.named('web')!;
    expect((again['HostConfig'] as Map)['Devices'], isNotEmpty);
    expect((again['State'] as Map)['Running'], isTrue);
  });

  test('a failed clean-up is only a note', () async {
    engine.intercept = (call, _) => call == 'DELETE /containers/old'
        ? errorBody(500, message: 'busy')
        : null;
    final deployed = await deploy();
    expect(deployed.note, contains('web-old-'));
    expect(engine.named('web')!['Id'], deployed.id);
  });

  test('a container renamed meanwhile is not touched', () async {
    engine.containers['old']!['Name'] = '/web2';
    final error = await failure();
    expect(error.kind, AppErrorKind.conflict);
    expect(engine.calls, ['GET /containers/old/json']);
  });

  test('another name makes a copy and leaves the original alone', () async {
    form.name = 'web-copy';
    final deployed = await deploy();
    expect(engine.containers.keys, unorderedEquals(['old', deployed.id]));
    expect(engine.calls, isNot(contains('POST /containers/old/stop')));
  });

  test('proxies and tunnels are recognised', () {
    expect(ContainerDeployer.mayCarryConnection(source), isTrue);
    expect(
      ContainerDeployer.mayCarryConnection(ContainerDetails({
        'Name': '/db',
        'Config': {'Image': 'postgres:16'},
      })),
      isFalse,
    );
  });
}
