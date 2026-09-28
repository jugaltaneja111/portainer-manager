import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/portainer_api.dart';

import '../support/stub_adapter.dart';

PortainerSession _session(
  StubAdapter adapter, {
  AuthMode mode = AuthMode.password,
  String secret = 'secret-password',
}) {
  final loginDio = Dio(BaseOptions(baseUrl: 'http://ptr.test'))
    ..httpClientAdapter = adapter;
  return PortainerSession(
    baseUrl: 'http://ptr.test',
    mode: mode,
    username: 'admin',
    secret: secret,
    allowBadCertificate: false,
    loginDio: loginDio,
  );
}

void main() {
  group('normalizeBaseUrl', () {
    test('adds http and keeps port and subpath', () {
      expect(normalizeBaseUrl('192.168.1.10:9000'), 'http://192.168.1.10:9000');
      expect(
        normalizeBaseUrl(' https://ptr.example.com/portainer/ '),
        'https://ptr.example.com/portainer',
      );
    });

    test('drops a trailing /api', () {
      expect(normalizeBaseUrl('https://host:9443/api'), 'https://host:9443');
      expect(normalizeBaseUrl('https://host/sub/api/'), 'https://host/sub');
    });

    test('rejects garbage and other schemes', () {
      expect(normalizeBaseUrl(''), '');
      expect(normalizeBaseUrl('http://'), '');
      expect(normalizeBaseUrl('ftp://host'), '');
    });
  });

  test('redactUrl hides token query parameters and user info', () {
    final uri = Uri.parse(
        'wss://user:pw@host/api/websocket/exec?token=abc&endpointId=1&id=x');
    final text = redactUrl(uri);
    expect(text, isNot(contains('abc')));
    expect(text, isNot(contains('pw')));
    expect(text, contains('endpointId=1'));
  });

  group('auth interceptor', () {
    test('password mode logs in once and sends the bearer token', () async {
      var logins = 0;
      final adapter = StubAdapter((options) {
        if (options.path.endsWith('/api/auth')) {
          logins++;
          expect(options.data,
              {'Username': 'admin', 'Password': 'secret-password'});
          return jsonBody({'jwt': 'jwt-1'});
        }
        expect(options.headers['Authorization'], 'Bearer jwt-1');
        return jsonBody({'Id': 1, 'Username': 'admin', 'Role': 1});
      });
      final session = _session(adapter);
      final api = PortainerApi(createDio(session, adapter: adapter));
      final results = await Future.wait([api.me(), api.me(), api.me()]);
      expect(results.map((u) => u.username), everyElement('admin'));
      expect(logins, 1, reason: 'concurrent requests share one login');
    });

    test('a 401 triggers one re-login and a retry', () async {
      var logins = 0;
      var calls = 0;
      final adapter = StubAdapter((options) {
        if (options.path.endsWith('/api/auth')) {
          logins++;
          return jsonBody({'jwt': 'jwt-$logins'});
        }
        calls++;
        if (options.headers['Authorization'] == 'Bearer jwt-1') {
          return errorBody(401, message: 'Invalid JWT token');
        }
        return jsonBody({'Id': 1, 'Username': 'admin', 'Role': 1});
      });
      final session = _session(adapter);
      final api = PortainerApi(createDio(session, adapter: adapter));
      final me = await api.me();
      expect(me.username, 'admin');
      expect(logins, 2);
      expect(calls, 2);
    });

    test('a second 401 is reported instead of looping', () async {
      var logins = 0;
      final adapter = StubAdapter((options) {
        if (options.path.endsWith('/api/auth')) {
          logins++;
          return jsonBody({'jwt': 'jwt-$logins'});
        }
        return errorBody(401, message: 'Invalid JWT token');
      });
      final session = _session(adapter);
      final api = PortainerApi(createDio(session, adapter: adapter));
      await expectLater(
        api.me(),
        throwsA(
            isA<AppError>().having((e) => e.kind, 'kind', AppErrorKind.auth)),
      );
      expect(logins, 2);
    });

    test('a wrong password maps to an auth error', () async {
      final adapter = StubAdapter((options) => jsonBody(
            {'message': 'Invalid credentials', 'details': 'Unauthorized'},
            statusCode: 422,
          ));
      final session = _session(adapter);
      final api = PortainerApi(createDio(session, adapter: adapter));
      await expectLater(
        api.me(),
        throwsA(isA<AppError>()
            .having((e) => e.kind, 'kind', AppErrorKind.auth)
            .having((e) => e.message, 'message', contains('password'))),
      );
    });

    test('token mode sends X-API-Key and never logs in', () async {
      final adapter = StubAdapter((options) {
        expect(options.path, isNot(endsWith('/api/auth')));
        expect(options.headers['X-API-Key'], 'ptr_token');
        expect(options.headers.containsKey('Authorization'), isFalse);
        return jsonBody({'Id': 3, 'Username': 'bot', 'Role': 2});
      });
      final session =
          _session(adapter, mode: AuthMode.token, secret: 'ptr_token');
      final api = PortainerApi(createDio(session, adapter: adapter));
      expect((await api.me()).username, 'bot');
      expect(await session.authHeaders(), {'X-API-Key': 'ptr_token'});
    });

    test('token mode does not retry a 401', () async {
      var calls = 0;
      final adapter = StubAdapter((options) {
        calls++;
        return errorBody(401, message: 'Invalid API key');
      });
      final session = _session(adapter, mode: AuthMode.token, secret: 'bad');
      final api = PortainerApi(createDio(session, adapter: adapter));
      await expectLater(api.me(), throwsA(isA<AppError>()));
      expect(calls, 1);
    });
  });

  group('error mapping', () {
    test('Portainer message and details are combined', () {
      expect(
        AppError.serverMessageOf({
          'message': 'Unable to find an environment',
          'details': 'Object not found inside the database',
        }),
        'Unable to find an environment: Object not found inside the database',
      );
      expect(AppError.serverMessageOf({'message': 'No such container: x'}),
          'No such container: x');
    });

    test('status codes map to kinds', () {
      expect(AppError.fromStatus(404, null).kind, AppErrorKind.notFound);
      expect(AppError.fromStatus(409, null).kind, AppErrorKind.conflict);
      expect(AppError.fromStatus(403, null).kind, AppErrorKind.forbidden);
      expect(AppError.fromStatus(500, 'x').kind, AppErrorKind.server);
      expect(AppError.fromStatus(422, 'bad').kind, AppErrorKind.validation);
    });
  });
}
