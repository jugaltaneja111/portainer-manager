import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/errors.dart';
import '../models/json_utils.dart';

/// Thin wrapper over dio that turns every failure into an [AppError].
class ApiBase {
  ApiBase(this.dio);

  final Dio dio;

  /// Docker answers 304 for "already started/stopped"; that is success.
  static bool _acceptNotModified(int? status) =>
      status != null && ((status >= 200 && status < 300) || status == 304);

  Future<Response<dynamic>> run(
    Future<Response<dynamic>> Function() request,
  ) async {
    try {
      return await request();
    } on DioException catch (error) {
      throw await _mapDioError(error);
    } on AppError {
      rethrow;
    } catch (error) {
      throw AppError(AppErrorKind.unknown, error.toString());
    }
  }

  /// A streamed error body has to be read before its message is known.
  static Future<AppError> _mapDioError(DioException error) async {
    final data = error.response?.data;
    if (data is ResponseBody) {
      try {
        final bytes = await data.stream.fold<List<int>>(
            <int>[],
            (all, chunk) =>
                all..addAll(chunk)).timeout(const Duration(seconds: 5));
        final text = utf8.decode(bytes, allowMalformed: true);
        Object? decoded = text;
        try {
          decoded = jsonDecode(text);
        } catch (_) {}
        return AppError.fromStatus(
          error.response?.statusCode ?? 0,
          AppError.serverMessageOf(decoded),
          error,
        );
      } catch (_) {
        // Fall through to the generic mapping.
      }
    }
    return AppError.fromDio(error);
  }

  Future<Response<dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
    ResponseType? responseType,
  }) {
    return run(
      () => dio.get(
        path,
        queryParameters: query,
        options:
            responseType == null ? null : Options(responseType: responseType),
      ),
    );
  }

  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final response = await get(path, query: query);
    return asMap(response.data);
  }

  Future<List<dynamic>> getJsonList(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final response = await get(path, query: query);
    return asList(response.data);
  }

  Future<Uint8List> getBytes(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final response = await get(
      path,
      query: query,
      responseType: ResponseType.bytes,
    );
    return _bytesOf(response.data);
  }

  Future<Response<dynamic>> post(
    String path, {
    Object? data,
    Map<String, dynamic>? query,
    Map<String, dynamic>? headers,
    ResponseType? responseType,
    Duration? receiveTimeout,
    void Function()? onSent,
  }) {
    return run(
      () => dio.post(
        path,
        data: data,
        queryParameters: query,
        onSendProgress: onSent == null
            ? null
            : (sent, total) {
                if (sent >= total) onSent();
              },
        options: Options(
          headers: headers,
          responseType: responseType,
          receiveTimeout: receiveTimeout,
          validateStatus: _acceptNotModified,
        ),
      ),
    );
  }

  Future<Map<String, dynamic>> postJson(
    String path, {
    Object? data,
    Map<String, dynamic>? query,
    Duration? receiveTimeout,
    void Function()? onSent,
  }) async {
    final response = await post(
      path,
      data: data,
      query: query,
      receiveTimeout: receiveTimeout,
      onSent: onSent,
    );
    return asMap(response.data);
  }

  Future<Uint8List> postBytes(
    String path, {
    Object? data,
    Map<String, dynamic>? query,
  }) async {
    final response = await post(
      path,
      data: data,
      query: query,
      responseType: ResponseType.bytes,
    );
    return _bytesOf(response.data);
  }

  Future<Response<dynamic>> put(
    String path, {
    Object? data,
    Map<String, dynamic>? query,
    Duration? receiveTimeout,
  }) {
    return run(
      () => dio.put(
        path,
        data: data,
        queryParameters: query,
        options: Options(receiveTimeout: receiveTimeout),
      ),
    );
  }

  Future<Map<String, dynamic>> putJson(
    String path, {
    Object? data,
    Map<String, dynamic>? query,
    Duration? receiveTimeout,
  }) async {
    final response = await put(
      path,
      data: data,
      query: query,
      receiveTimeout: receiveTimeout,
    );
    return asMap(response.data);
  }

  Future<Response<dynamic>> delete(
    String path, {
    Map<String, dynamic>? query,
    Object? data,
    Duration? receiveTimeout,
  }) {
    return run(
      () => dio.delete(
        path,
        queryParameters: query,
        data: data,
        options: Options(receiveTimeout: receiveTimeout),
      ),
    );
  }

  /// Opens a long-lived response (logs with follow, stats, events, image
  /// pulls) and returns its body. Cancel [cancelToken] to close it.
  Future<Stream<Uint8List>> openStream(
    String method,
    String path, {
    Map<String, dynamic>? query,
    Object? data,
    Map<String, dynamic>? headers,
    CancelToken? cancelToken,
    // Zero disables the receive timeout: most of these bodies never finish.
    // Otherwise it is the longest silence allowed between two chunks.
    Duration receiveTimeout = Duration.zero,
  }) async {
    final response = await run(
      () => dio.request<ResponseBody>(
        path,
        data: data,
        queryParameters: query,
        cancelToken: cancelToken,
        options: Options(
          method: method,
          headers: headers,
          responseType: ResponseType.stream,
          receiveTimeout: receiveTimeout,
        ),
      ),
    );
    final body = response.data;
    if (body is! ResponseBody) return const Stream.empty();
    return body.stream;
  }

  static Uint8List _bytesOf(Object? data) {
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    if (data is List) {
      return Uint8List.fromList(
        data.map((element) => (element as num).toInt()).toList(),
      );
    }
    return Uint8List(0);
  }
}
