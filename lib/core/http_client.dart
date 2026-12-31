import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import 'access_token.dart';
import 'errors.dart';

const Duration kConnectTimeout = Duration(seconds: 8);
const Duration kReceiveTimeout = Duration(seconds: 60);

/// For calls that Portainer answers only once the work is done: recreate,
/// stop, and deploying a stack. A dropped connection must still end somewhere.
const Duration kLongOperationTimeout = Duration(minutes: 10);
const String kApiPrefix = '/api';
const String kUserAgent = 'PortainerManager';

enum AuthMode { password, token }

/// Normalises what a user types into `scheme://host[:port][/subpath]`.
/// A trailing `/api` is dropped because every request path starts with it.
String normalizeBaseUrl(String input) {
  var value = input.trim();
  if (value.isEmpty) return '';
  if (!value.contains('://')) {
    value = 'http://$value';
  }
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) return '';
  if (uri.scheme != 'http' && uri.scheme != 'https') return '';
  final buffer = StringBuffer('${uri.scheme}://${uri.host}');
  if (uri.hasPort) {
    buffer.write(':${uri.port}');
  }
  var path = uri.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  if (path.toLowerCase().endsWith(kApiPrefix)) {
    path = path.substring(0, path.length - kApiPrefix.length);
  }
  if (path.isNotEmpty && !path.startsWith('/')) {
    path = '/$path';
  }
  buffer.write(path);
  return buffer.toString();
}

AppError mapError(Object error) {
  if (error is AppError) return error;
  if (error is DioException) return AppError.fromDio(error);
  return AppError(AppErrorKind.unknown, error.toString());
}

/// Removes secrets from a URL before it is logged: the `token` query
/// parameter old Portainer WebSocket URLs carried, and any user info.
String redactUrl(Uri uri) {
  final query = Map<String, String>.of(uri.queryParameters);
  for (final key in const ['token', 'apiKey', 'api_key', 'X-API-Key']) {
    if (query.containsKey(key)) query[key] = '***';
  }
  return uri
      .replace(
        userInfo: uri.userInfo.isEmpty ? null : '***',
        queryParameters: query.isEmpty ? null : query,
      )
      .toString();
}

/// Holds the credentials of one server and produces the auth headers.
///
/// Password mode logs in with `POST /api/auth` on first use and again when a
/// request comes back 401 (the JWT lives about 8 hours). Token mode sends the
/// access token as `X-API-Key` and never logs in.
class PortainerSession {
  PortainerSession({
    required this.baseUrl,
    required this.mode,
    required this.username,
    required String secret,
    required this.allowBadCertificate,
    this.access,
    Dio? loginDio,
  })  : _secret = secret,
        _loginDio = loginDio ??
            createBareDio(
              baseUrl: baseUrl,
              allowBadCertificate: allowBadCertificate,
              access: access,
            );

  final String baseUrl;
  final AuthMode mode;
  final String username;
  final bool allowBadCertificate;

  /// Gets the app through a Cloudflare Access login in front of the server.
  final AccessServiceToken? access;
  final String _secret;
  final Dio _loginDio;

  String? _jwt;
  Future<String>? _pendingLogin;

  bool get hasJwt => _jwt != null;

  Future<Map<String, String>> authHeaders() async {
    if (mode == AuthMode.token) return {'X-API-Key': _secret};
    final jwt = _jwt ?? await login();
    return {'Authorization': 'Bearer $jwt'};
  }

  /// Everything a WebSocket upgrade needs. HTTP requests get the Access
  /// headers from [AccessInterceptor] instead.
  Future<Map<String, String>> socketHeaders() async => {
        ...await authHeaders(),
        ...?access?.headers,
      };

  /// Logs in once; concurrent callers share the same attempt.
  Future<String> login() {
    if (mode == AuthMode.token) {
      throw StateError('Token sessions do not log in.');
    }
    return _pendingLogin ??= _doLogin().whenComplete(() {
      _pendingLogin = null;
    });
  }

  Future<String> _doLogin() async {
    try {
      final response = await _loginDio.post<dynamic>(
        '$kApiPrefix/auth',
        data: {'Username': username, 'Password': _secret},
      );
      final data = response.data;
      final jwt = data is Map ? data['jwt'] : null;
      if (jwt is! String || jwt.isEmpty) {
        throw const AppError(
          AppErrorKind.auth,
          'The server did not return a session token.',
        );
      }
      _jwt = jwt;
      return jwt;
    } on DioException catch (error) {
      throw AppError.fromDio(error);
    }
  }

  void invalidate() => _jwt = null;

  void close() => _loginDio.close(force: true);
}

/// Adds the session's auth header to every request and, in password mode,
/// logs in again once when a request comes back 401.
///
/// Deliberately not a QueuedInterceptor: the retry goes through this same
/// interceptor, and a queued onError would wait on itself if the retry also
/// failed. Concurrent re-logins are merged by [PortainerSession.login].
class PortainerAuthInterceptor extends Interceptor {
  PortainerAuthInterceptor(this.session, this.dio);

  final PortainerSession session;
  final Dio dio;

  static const String _retriedKey = 'ptr.retried';

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    try {
      options.headers.addAll(await session.authHeaders());
      handler.next(options);
    } catch (error) {
      handler.reject(
        DioException(requestOptions: options, error: mapError(error)),
        true,
      );
    }
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;
    final canRetry = err.response?.statusCode == 401 &&
        session.mode == AuthMode.password &&
        options.extra[_retriedKey] != true;
    if (!canRetry) {
      handler.next(err);
      return;
    }
    try {
      session.invalidate();
      await session.login();
      options.extra[_retriedKey] = true;
      options.headers.addAll(await session.authHeaders());
      final response = await dio.fetch<dynamic>(options);
      handler.resolve(response);
    } catch (error) {
      handler.next(
        error is DioException
            ? error
            : DioException(requestOptions: options, error: mapError(error)),
      );
    }
  }
}

bool _isAccessLoginPage(Uri uri) =>
    uri.host == 'cloudflareaccess.com' ||
    uri.host.endsWith('.cloudflareaccess.com') ||
    uri.path.startsWith('/cdn-cgi/access/');

String accessLoginMessage({required bool tokenSent}) => tokenSent
    ? 'Cloudflare Access did not accept this server\'s service token. Check '
        'the client ID and secret, that the token has not expired, and that '
        'the application has a policy with the action "Service Auth" for it.'
    : 'This address is behind a Cloudflare Access login. Edit this server and '
        'add a service token under "Cloudflare Access".';

/// Recognises an answer that came from something in front of Portainer
/// (Cloudflare Access, or a page of another site) and explains it. Null when
/// the answer is Portainer's own.
AppError? frontDoorError(Response<dynamic> response,
    {required bool tokenSent}) {
  final status = response.statusCode ?? 0;
  final requested = response.requestOptions.uri;
  final location = response.headers.value('location');
  final target = location == null ? null : Uri.tryParse(location);
  final redirect =
      status >= 300 && status < 400 && status != 304 && target != null
          ? requested.resolveUri(target)
          : null;

  AppError access(String message) =>
      AppError(AppErrorKind.accessLogin, message, statusCode: status);

  if (_isAccessLoginPage(redirect ?? response.realUri)) {
    return access(accessLoginMessage(tokenSent: tokenSent));
  }
  if (redirect != null && tokenSent) {
    // Not followed: the token must not reach another address.
    return access(
      'The server redirected to ${redirect.origin}. The app does not follow '
      'redirects with a service token; enter the final address instead.',
    );
  }

  final contentType = response.headers.value('content-type') ?? '';
  final html = contentType.contains('text/html');
  final refused = status == 401 || status == 403;
  final viaCloudflare = response.headers.value('cf-ray') != null ||
      (response.headers.value('server') ?? '').contains('cloudflare');
  if (refused && viaCloudflare) {
    if (response.headers.value('cf-mitigated') != null) {
      return access(
        'Cloudflare\'s bot protection stopped the app (HTTP $status). Add a '
        'rule in Cloudflare that skips it for this address.',
      );
    }
    // Portainer refuses with {"message": ...}.
    final data = response.data;
    if (html || (data is Map && data['message'] is! String)) {
      return access(
        'Cloudflare refused the request (HTTP $status). '
        '${accessLoginMessage(tokenSent: tokenSent)}',
      );
    }
  }
  if (html && status >= 200 && status < 300) {
    return access(
      'This address answered with a web page instead of Portainer\'s data. '
      'Check the address, and whether a login page sits in front of it.',
    );
  }
  return null;
}

/// Sends the Cloudflare Access service token with every request to the
/// server's own address, and nowhere else, and turns a login page that comes
/// back in place of Portainer's answer into a clear error.
class AccessInterceptor extends Interceptor {
  AccessInterceptor(String baseUrl, this.access) : _base = Uri.parse(baseUrl);

  final Uri _base;
  final AccessServiceToken? access;

  bool _isOwnAddress(Uri uri) =>
      uri.scheme == _base.scheme &&
      uri.host == _base.host &&
      uri.port == _base.port;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final token = access;
    if (token != null && _isOwnAddress(options.uri)) {
      options.headers.addAll(token.headers);
    }
    handler.next(options);
  }

  @override
  void onResponse(
      Response<dynamic> response, ResponseInterceptorHandler handler) {
    final error = frontDoorError(response, tokenSent: access != null);
    if (error == null) {
      handler.next(response);
      return;
    }
    _discard(response);
    handler.reject(
      DioException(requestOptions: response.requestOptions, error: error),
      true,
    );
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final response = err.response;
    final error = response == null
        ? null
        : frontDoorError(response, tokenSent: access != null);
    if (error == null) {
      handler.next(err);
      return;
    }
    _discard(response!);
    // Without the response: logging in to Portainer again can't help here.
    handler.next(
      DioException(requestOptions: err.requestOptions, error: error),
    );
  }

  /// Frees the connection of a streamed answer nobody will read.
  static void _discard(Response<dynamic> response) {
    final data = response.data;
    if (data is ResponseBody) {
      unawaited(data.stream.listen(null, onError: (_) {}).cancel());
    }
  }
}

class RedactingLogInterceptor extends Interceptor {
  RedactingLogInterceptor({this.enabled = kDebugMode});

  final bool enabled;

  static const String _name = 'ptr.http';

  void _log(String message) {
    if (!enabled) return;
    developer.log(message, name: _name);
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    _log('-> ${options.method} ${redactUrl(options.uri)}');
    handler.next(options);
  }

  @override
  void onResponse(
      Response<dynamic> response, ResponseInterceptorHandler handler) {
    _log(
      '<- ${response.statusCode} ${response.requestOptions.method} '
      '${redactUrl(response.requestOptions.uri)}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    _log(
      '!! ${err.type.name} ${err.requestOptions.method} '
      '${redactUrl(err.requestOptions.uri)} ${err.response?.statusCode ?? ''}',
    );
    handler.next(err);
  }
}

HttpClient createHttpClient({
  required bool allowBadCertificate,
  Duration connectTimeout = kConnectTimeout,
}) {
  final client = HttpClient()
    ..connectionTimeout = connectTimeout
    ..userAgent = kUserAgent;
  if (allowBadCertificate) {
    client.badCertificateCallback =
        (X509Certificate cert, String host, int port) => true;
  }
  return client;
}

/// A dio without auth, used for the login call and the public status probe.
Dio createBareDio({
  required String baseUrl,
  bool allowBadCertificate = false,
  AccessServiceToken? access,
  Duration connectTimeout = kConnectTimeout,
  Duration receiveTimeout = kReceiveTimeout,
}) {
  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      sendTimeout: connectTimeout,
      responseType: ResponseType.json,
      // dart:io copies unknown headers to whatever host a redirect names.
      followRedirects: access == null,
      headers: const {
        Headers.acceptHeader: 'application/json',
        'User-Agent': kUserAgent,
      },
    ),
  );
  dio.interceptors.add(AccessInterceptor(baseUrl, access));
  dio.interceptors.add(RedactingLogInterceptor());
  dio.httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () => createHttpClient(
      allowBadCertificate: allowBadCertificate,
      connectTimeout: connectTimeout,
    ),
  );
  return dio;
}

Dio createDio(
  PortainerSession session, {
  Duration connectTimeout = kConnectTimeout,
  Duration receiveTimeout = kReceiveTimeout,
  HttpClientAdapter? adapter,
}) {
  final dio = createBareDio(
    baseUrl: session.baseUrl,
    allowBadCertificate: session.allowBadCertificate,
    access: session.access,
    connectTimeout: connectTimeout,
    receiveTimeout: receiveTimeout,
  );
  if (adapter != null) dio.httpClientAdapter = adapter;
  // After AccessInterceptor, so that a refusal by Cloudflare is not mistaken
  // for an expired Portainer session.
  final front = dio.interceptors.indexWhere((i) => i is AccessInterceptor);
  dio.interceptors.insert(front + 1, PortainerAuthInterceptor(session, dio));
  return dio;
}
