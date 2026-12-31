import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/access_token.dart';
import '../../core/errors.dart';
import '../../core/http_client.dart';

/// A console connection to `/api/websocket/exec` or `/api/websocket/attach`.
///
/// Portainer 2.45 wants the auth as an upgrade header (`Authorization` or
/// `X-API-Key`); the old `?token=` query parameter is rejected.
class ExecSocket {
  ExecSocket._(this._socket) {
    final decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_ChunkSink(_output));
    _subscription = _socket.listen(
      (message) {
        if (message is String) {
          _output.add(message);
        } else if (message is List<int>) {
          decoder.add(message);
        }
      },
      onError: (Object error) {
        _output.addError(mapError(error));
      },
      onDone: () {
        decoder.close();
        _output.close();
      },
      cancelOnError: false,
    );
  }

  final WebSocket _socket;
  final StreamController<String> _output = StreamController<String>();
  late final StreamSubscription<dynamic> _subscription;

  /// Terminal output, decoded as UTF-8. Closes when the shell exits.
  Stream<String> get output => _output.stream;

  int? get closeCode => _socket.closeCode;

  static Uri buildUri(
    String baseUrl, {
    required int environmentId,
    required String id,
    bool attach = false,
  }) {
    final base = Uri.parse(baseUrl);
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}/api/websocket/${attach ? 'attach' : 'exec'}',
      queryParameters: {'endpointId': '$environmentId', 'id': id},
    );
  }

  /// [headers] come from [PortainerSession.socketHeaders]. When they hold a
  /// Cloudflare Access token, redirects are not followed: dart:io would copy
  /// the token to whatever host the redirect names.
  static Future<ExecSocket> connect(
    Uri uri, {
    required Map<String, String> headers,
    required bool allowBadCertificate,
    Duration timeout = kConnectTimeout,
  }) async {
    final hasAccessToken = headers.containsKey(AccessServiceToken.secretHeader);
    final client = createHttpClient(
      allowBadCertificate: allowBadCertificate,
      connectTimeout: timeout,
    );
    try {
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: headers,
        customClient: hasAccessToken ? _NoRedirectClient(client) : client,
      ).timeout(timeout);
      socket.pingInterval = const Duration(seconds: 20);
      return ExecSocket._(socket);
    } on WebSocketException catch (error) {
      final status = error.httpStatusCode ?? 0;
      if (hasAccessToken && status >= 300 && status < 400) {
        throw AppError(
          AppErrorKind.accessLogin,
          accessLoginMessage(tokenSent: true),
          statusCode: status,
          cause: error,
        );
      }
      // A rejected upgrade (expired session, wrong id) ends up here.
      throw AppError(
        AppErrorKind.auth,
        'The server refused the console connection. ${error.message}'.trim(),
        cause: error,
      );
    } on TimeoutException {
      throw const AppError(
        AppErrorKind.timeout,
        'The console did not connect in time.',
      );
    } catch (error) {
      throw mapError(error);
    }
  }

  void send(String data) {
    if (_socket.readyState == WebSocket.open) _socket.add(data);
  }

  Future<void> close() async {
    await _subscription.cancel();
    await _socket.close();
    if (!_output.isClosed) await _output.close();
  }
}

/// Opens requests that don't follow redirects. `WebSocket.connect` offers no
/// such option; [openUrl] is all it uses of its client.
class _NoRedirectClient implements HttpClient {
  _NoRedirectClient(this._inner);

  final HttpClient _inner;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      (await _inner.openUrl(method, url))..followRedirects = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ChunkSink implements Sink<String> {
  _ChunkSink(this._controller);

  final StreamController<String> _controller;

  @override
  void add(String data) {
    if (data.isNotEmpty && !_controller.isClosed) _controller.add(data);
  }

  @override
  void close() {}
}
