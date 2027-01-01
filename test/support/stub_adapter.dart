import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

ResponseBody jsonBody(
  Object? payload, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    payload == null ? '' : jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...?headers,
    },
  );
}

ResponseBody emptyBody({int statusCode = 200}) {
  return ResponseBody.fromString(
    '',
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody errorBody(int statusCode, {String message = 'error'}) {
  return jsonBody({'message': message}, statusCode: statusCode);
}

class StubAdapter implements HttpClientAdapter {
  StubAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  final List<RequestOptions> requests = [];

  RequestOptions get lastRequest => requests.last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await requestStream?.drain<void>(); // Sent, as far as dio can tell.
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

StubAdapter stubJson(Object? payload, {int statusCode = 200}) {
  return StubAdapter((options) => jsonBody(payload, statusCode: statusCode));
}

StubAdapter stubStatus(int statusCode, {String message = 'error'}) {
  return StubAdapter(
    (options) => errorBody(statusCode, message: message),
  );
}

StubAdapter stubConnectionError() {
  return StubAdapter(
    (options) => throw DioException.connectionError(
      requestOptions: options,
      reason: 'stub offline',
    ),
  );
}
