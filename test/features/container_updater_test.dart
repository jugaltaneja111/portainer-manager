import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/features/containers/container_updater.dart';

import '../support/fake_engine.dart';
import '../support/stub_adapter.dart';

const _recreate = 'POST /api/docker/1/containers/old/recreate';

void main() {
  late FakeEngine engine;
  late ContainerUpdater updater;
  late List<String> statuses;
  late List<Object?> recreateBodies;

  Map<String, dynamic> app(String id) => {
        'Id': id,
        'Name': '/app',
        'State': {'Status': 'running', 'Running': true},
        'Config': {'Image': 'ghcr.io/owner/app:1'},
      };

  /// What Portainer does on recreate, whoever is still listening.
  void replace() {
    engine.containers
      ..remove('old')
      ..['fresh'] = app('fresh');
  }

  setUp(() {
    statuses = [];
    recreateBodies = [];
    engine = FakeEngine()..containers['old'] = app('old');
    updater = ContainerUpdater(
      engine.docker,
      pollInterval: const Duration(milliseconds: 5),
      pollFor: const Duration(milliseconds: 60),
    );
  });

  void onCalls(ResponseBody? Function(String call, RequestOptions o) handler) {
    engine.intercept = (call, options) {
      if (call == _recreate) recreateBodies.add(options.data);
      return handler(call, options);
    };
  }

  Future<String> update() =>
      updater.recreate('old', pullImage: true, onStatus: statuses.add);

  test('pulls first with progress, then recreates without a pull', () async {
    onCalls((call, options) {
      if (call == 'POST /images/create') {
        expect(options.receiveTimeout, kLongOperationTimeout);
        return ResponseBody.fromString(
          '{"id":"l1","status":"Downloading",'
          '"progressDetail":{"current":50,"total":200}}\n',
          200,
        );
      }
      if (call == _recreate) {
        expect(options.receiveTimeout, kLongOperationTimeout);
        replace();
        return jsonBody(app('fresh'));
      }
      return null;
    });
    expect(await update(), 'fresh');
    expect(recreateBodies, [
      {'PullImage': false},
    ]);
    expect(statuses, contains('Pulling ghcr.io/owner/app:1… 25%'));
  });

  test('uses the login saved for the registry', () async {
    onCalls((call, options) {
      if (call == 'GET /api/endpoints/1/registries') {
        return jsonBody([
          {
            'Id': 4,
            'Type': 8,
            'URL': 'ghcr.io',
            'Authentication': true,
            'Username': 'owner',
          },
        ]);
      }
      if (call == 'POST /images/create') {
        expect(options.headers['X-Registry-Auth'], 'eyJyZWdpc3RyeUlkIjo0fQ==');
      }
      if (call == _recreate) return jsonBody(app('fresh'));
      return null;
    });
    expect(await update(), 'fresh');
  });

  test('lets Portainer pull when the registry refuses the app', () async {
    onCalls((call, options) {
      if (call == 'POST /images/create') {
        return errorBody(500, message: 'denied: requires a login');
      }
      if (call == _recreate) return jsonBody(app('fresh'));
      return null;
    });
    expect(await update(), 'fresh');
    expect(recreateBodies, [
      {'PullImage': true},
    ]);
  });

  test('lets Portainer pull when the connection breaks off', () async {
    onCalls((call, options) {
      if (call == 'POST /images/create') {
        return ResponseBody(
          Stream<Uint8List>.error(StateError('connection closed')),
          200,
        );
      }
      if (call == _recreate) return jsonBody(app('fresh'));
      return null;
    });
    expect(await update(), 'fresh');
    expect(recreateBodies, [
      {'PullImage': true},
    ]);
  });

  test('a pull that fails for good leaves the container alone', () async {
    onCalls((call, options) => call == 'POST /images/create'
        ? ResponseBody.fromString('{"error":"manifest unknown"}\n', 200)
        : null);
    await expectLater(
      update(),
      throwsA(isA<AppError>()
          .having((e) => e.message, 'message', contains('manifest unknown'))
          .having((e) => e.message, 'message', contains('left alone'))),
    );
    expect(recreateBodies, isEmpty);
  });

  test('no answer in time, but Portainer finished: that is a success',
      () async {
    onCalls((call, options) {
      if (call != _recreate) return null;
      Timer(const Duration(milliseconds: 20), replace);
      throw DioException.receiveTimeout(
        timeout: const Duration(minutes: 10),
        requestOptions: options,
      );
    });
    expect(await update(), 'fresh');
  });

  test('a proxy giving up (524) is treated the same', () async {
    onCalls((call, options) {
      if (call != _recreate) return null;
      Timer(const Duration(milliseconds: 20), replace);
      return ResponseBody.fromString('<html></html>', 524);
    });
    expect(await update(), 'fresh');
  });

  test('still not done after waiting: says so instead of "failed"', () async {
    onCalls((call, options) =>
        call == _recreate ? errorBody(524, message: '') : null);
    await expectLater(
      update(),
      throwsA(isA<AppError>()
          .having((e) => e.kind, 'kind', AppErrorKind.timeout)
          .having((e) => e.message, 'message', contains('still working'))),
    );
  });

  test('a real failure is reported at once', () async {
    onCalls((call, options) => call == _recreate
        ? errorBody(500, message: 'create container error')
        : null);
    await expectLater(
      update(),
      throwsA(
          isA<AppError>().having((e) => e.kind, 'kind', AppErrorKind.server)),
    );
  });
}
