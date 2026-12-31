@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/core/access_token.dart';
import 'package:ptmanager/core/errors.dart';
import 'package:ptmanager/core/http_client.dart';
import 'package:ptmanager/data/api/exec_socket.dart';
import 'package:ptmanager/data/api/portainer_api.dart';

import '../support/stub_adapter.dart';

const _token = AccessServiceToken(
  clientId: 'client-1.access',
  clientSecret: 'cfast_topsecret',
);

PortainerSession _session(
  String baseUrl, {
  AccessServiceToken? access = _token,
  AuthMode mode = AuthMode.token,
}) =>
    PortainerSession(
      baseUrl: baseUrl,
      mode: mode,
      username: 'admin',
      secret: 'ptr_key',
      allowBadCertificate: false,
      access: access,
    );

Matcher _accessError(String text) => throwsA(
      isA<AppError>()
          .having((e) => e.kind, 'kind', AppErrorKind.accessLogin)
          .having((e) => e.message, 'message', contains(text))
          .having((e) => '$e ${e.title}', 'text',
              isNot(contains(_token.clientSecret))),
    );

/// A local server that records what it is asked.
class _Server {
  _Server._(this._server, this.handler) {
    _server.listen((request) async {
      seen.add(request.headers);
      paths.add(request.uri.path);
      await handler(request);
    });
  }

  static Future<_Server> start(
    FutureOr<void> Function(HttpRequest request) handler,
  ) async =>
      _Server._(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        handler,
      );

  final HttpServer _server;
  final FutureOr<void> Function(HttpRequest request) handler;
  final List<HttpHeaders> seen = [];
  final List<String> paths = [];

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);
}

Future<void> _json(HttpRequest request, Object body, {int status = 200}) {
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  return request.response.close();
}

void main() {
  group('token', () {
    test('clean drops the header name Cloudflare copies along', () {
      expect(AccessServiceToken.clean(' CF-Access-Client-Id: abc.access\n'),
          'abc.access');
      expect(AccessServiceToken.clean('cf-access-client-secret:xyz'), 'xyz');
      expect(AccessServiceToken.clean('abc.access'), 'abc.access');
    });

    test('survives storage, and never prints itself', () {
      final copy = AccessServiceToken.decode(_token.encode())!;
      expect(copy.headers, _token.headers);
      expect('$_token', isNot(contains('topsecret')));
      expect(AccessServiceToken.decode(null), isNull);
      expect(AccessServiceToken.decode('not json'), isNull);
      expect(AccessServiceToken.isUsable('a b'), isFalse);
      expect(AccessServiceToken.isUsable('a\nb'), isFalse);
    });
  });

  group('against a local server', () {
    test('every request, the login included, carries both headers', () async {
      final server = await _Server.start((request) =>
          request.uri.path == '/api/auth'
              ? _json(request, {'jwt': 'jwt-1'})
              : _json(request, {'Id': 1, 'Username': 'admin', 'Role': 1}));
      addTearDown(server.close);
      final api = PortainerApi(
          createDio(_session(server.url, mode: AuthMode.password)));
      expect((await api.me()).username, 'admin');
      expect(server.paths, ['/api/auth', '/api/users/me']);
      for (final headers in server.seen) {
        expect(headers.value('cf-access-client-id'), _token.clientId);
        expect(headers.value('cf-access-client-secret'), _token.clientSecret);
      }
    });

    test('without a token nothing is added and redirects still work', () async {
      final server = await _Server.start((request) {
        if (request.uri.path == '/api/users/me') {
          return request.response.redirect(Uri.parse('/moved'));
        }
        return _json(request, {'Id': 1, 'Username': 'admin', 'Role': 1});
      });
      addTearDown(server.close);
      final api = PortainerApi(createDio(_session(server.url, access: null)));
      expect((await api.me()).username, 'admin');
      expect(server.seen.first.value('cf-access-client-id'), isNull);
    });

    test('the token never follows a redirect to another host', () async {
      final other = await _Server.start((request) => _json(request, {}));
      addTearDown(other.close);
      final server = await _Server.start(
          (request) => request.response.redirect(Uri.parse(other.url)));
      addTearDown(server.close);
      final api = PortainerApi(createDio(_session(server.url)));
      await expectLater(api.me(), _accessError('redirected to ${other.url}'));
      await expectLater(
        api.docker(1).events(cancelToken: CancelToken()),
        _accessError('redirected'),
      );
      expect(other.seen, isEmpty);
    });

    test('the console upgrade carries the headers', () async {
      final server = await _Server.start((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.add('hello');
        await socket.close();
      });
      addTearDown(server.close);
      final session = _session(server.url);
      final socket = await ExecSocket.connect(
        ExecSocket.buildUri(session.baseUrl, environmentId: 1, id: 'x'),
        headers: await session.socketHeaders(),
        allowBadCertificate: false,
      );
      expect(await socket.output.join(), 'hello');
      final headers = server.seen.single;
      expect(headers.value('x-api-key'), 'ptr_key');
      expect(headers.value('cf-access-client-id'), _token.clientId);
      expect(headers.value('cf-access-client-secret'), _token.clientSecret);
    });

    test('the console upgrade does not follow a redirect', () async {
      final other = await _Server.start((request) => _json(request, {}));
      addTearDown(other.close);
      final server = await _Server.start(
          (request) => request.response.redirect(Uri.parse(other.url)));
      addTearDown(server.close);
      final session = _session(server.url);
      await expectLater(
        ExecSocket.connect(
          ExecSocket.buildUri(session.baseUrl, environmentId: 1, id: 'x'),
          headers: await session.socketHeaders(),
          allowBadCertificate: false,
        ),
        _accessError('did not accept'),
      );
      expect(other.seen, isEmpty);
    });
  });

  group('a login page in place of Portainer', () {
    ResponseBody html(int status, {Map<String, List<String>>? headers}) =>
        ResponseBody.fromString(
          '<!DOCTYPE html><title>Sign in</title>',
          status,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
            ...?headers,
          },
        );

    PortainerApi apiWith(
      ResponseBody Function(RequestOptions options) handler, {
      AccessServiceToken? access,
    }) =>
        PortainerApi(createDio(
          _session('https://ptr.test', access: access),
          adapter: StubAdapter(handler),
        ));

    test('a redirect to the Access login says what to add', () async {
      final api = apiWith((_) => html(302, headers: {
            'location': [
              'https://team.cloudflareaccess.com/cdn-cgi/access/login/ptr.test',
            ],
          }));
      await expectLater(api.me(), _accessError('add a service token'));
    });

    test('with a token it says what to check', () async {
      final api = apiWith(
        (_) => html(302, headers: {
          'location': [
            'https://team.cloudflareaccess.com/cdn-cgi/access/login/ptr.test',
          ],
        }),
        access: _token,
      );
      await expectLater(api.me(), _accessError('Service Auth'));
    });

    test('a followed redirect that ends on the login page is noticed',
        () async {
      final api = apiWith((_) => ResponseBody.fromString(
            '<html></html>',
            200,
            headers: {
              Headers.contentTypeHeader: ['text/html'],
            },
            isRedirect: true,
            redirects: [
              RedirectRecord(302, 'GET',
                  Uri.parse('https://team.cloudflareaccess.com/login')),
            ],
          ));
      await expectLater(api.me(), _accessError('Cloudflare Access login'));
    });

    test('a page is never taken for an empty answer', () async {
      final api = apiWith((_) => html(200));
      await expectLater(api.environments(), _accessError('web page'));
    });

    test('a refusal by Cloudflare is not a wrong Portainer login', () async {
      var calls = 0;
      final adapter = StubAdapter((_) {
        calls++;
        return html(401, headers: {
          'cf-ray': ['1'],
        });
      });
      final session = _session('https://ptr.test', mode: AuthMode.password);
      final api = PortainerApi(createDio(
        PortainerSession(
          baseUrl: session.baseUrl,
          mode: AuthMode.password,
          username: 'admin',
          secret: 'pw',
          allowBadCertificate: false,
          access: _token,
          loginDio: createBareDio(baseUrl: session.baseUrl, access: _token)
            ..httpClientAdapter = StubAdapter((_) => jsonBody({'jwt': 'j'})),
        ),
        adapter: adapter,
      ));
      await expectLater(api.me(), _accessError('HTTP 401'));
      expect(calls, 1, reason: 'no second login for a Cloudflare refusal');
    });

    test('Portainer\'s own refusal keeps its message', () async {
      final api = apiWith((_) => jsonBody(
            {'message': 'Access denied to resource', 'details': 'Forbidden'},
            statusCode: 403,
            headers: {
              'cf-ray': ['1'],
              'server': ['cloudflare'],
            },
          ));
      await expectLater(
        api.me(),
        throwsA(isA<AppError>()
            .having((e) => e.kind, 'kind', AppErrorKind.forbidden)
            .having((e) => e.message, 'message', contains('Access denied'))),
      );
    });
  });

  test('a proxy that stops waiting is a timeout, not a server error', () {
    for (final status in [504, 524]) {
      expect(AppError.fromStatus(status, null).kind, AppErrorKind.timeout);
    }
    expect(AppError.serverMessageOf('<html>502</html>'), isNull);
  });
}
