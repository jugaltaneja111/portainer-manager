import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  static Future<ExecSocket> connect(
    Uri uri, {
    required Map<String, String> headers,
    required bool allowBadCertificate,
    Duration timeout = kConnectTimeout,
  }) async {
    try {
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: headers,
        customClient: createHttpClient(
          allowBadCertificate: allowBadCertificate,
          connectTimeout: timeout,
        ),
      ).timeout(timeout);
      socket.pingInterval = const Duration(seconds: 20);
      return ExecSocket._(socket);
    } on WebSocketException catch (error) {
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
