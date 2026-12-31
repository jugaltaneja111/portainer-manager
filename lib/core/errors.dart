import 'dart:io';

import 'package:dio/dio.dart';

enum AppErrorKind {
  auth,
  forbidden,
  notFound,
  conflict,
  unsupported,
  validation,
  server,
  network,
  timeout,
  tls,

  /// Cloudflare Access (or another login in front of the server) answered
  /// in place of Portainer.
  accessLogin,
  cancelled,
  unknown,
}

class AppError implements Exception {
  const AppError(this.kind, this.message, {this.statusCode, this.cause});

  final AppErrorKind kind;
  final String message;
  final int? statusCode;
  final Object? cause;

  bool get isUnsupported => kind == AppErrorKind.unsupported;
  bool get isAuthFailure => kind == AppErrorKind.auth;

  /// The server's settings in the app are the place to fix this.
  bool get needsServerSettings =>
      kind == AppErrorKind.auth || kind == AppErrorKind.accessLogin;
  bool get isNotFound => kind == AppErrorKind.notFound;
  bool get isOffline =>
      kind == AppErrorKind.network || kind == AppErrorKind.timeout;
  bool get isRetryable =>
      kind == AppErrorKind.network ||
      kind == AppErrorKind.timeout ||
      kind == AppErrorKind.server;

  String get title {
    switch (kind) {
      case AppErrorKind.auth:
        return 'Authentication failed';
      case AppErrorKind.forbidden:
        return 'Not allowed';
      case AppErrorKind.notFound:
        return 'Not found';
      case AppErrorKind.conflict:
        return 'Conflict';
      case AppErrorKind.unsupported:
        return 'Not supported';
      case AppErrorKind.validation:
        return 'Invalid request';
      case AppErrorKind.server:
        return 'Server error';
      case AppErrorKind.network:
        return 'Cannot reach server';
      case AppErrorKind.timeout:
        return 'Request timed out';
      case AppErrorKind.tls:
        return 'TLS problem';
      case AppErrorKind.accessLogin:
        return 'Blocked in front of Portainer';
      case AppErrorKind.cancelled:
        return 'Cancelled';
      case AppErrorKind.unknown:
        return 'Something went wrong';
    }
  }

  static AppError noServerSelected() => const AppError(
        AppErrorKind.unknown,
        'No server is selected. Add or pick a server profile first.',
      );

  static AppError noEnvironment() => const AppError(
        AppErrorKind.unknown,
        'No environment is selected. Pick a Docker environment first.',
      );

  factory AppError.fromDio(DioException exception) {
    final response = exception.response;
    final status = response?.statusCode;
    final serverMessage = serverMessageOf(response?.data);

    switch (exception.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return AppError(
          AppErrorKind.timeout,
          'The server did not respond in time.',
          statusCode: status,
          cause: exception,
        );
      case DioExceptionType.badCertificate:
        return AppError(
          AppErrorKind.tls,
          'The server certificate could not be verified. Enable "Trust '
          'self-signed certificate" for this server if it is expected.',
          statusCode: status,
          cause: exception,
        );
      case DioExceptionType.connectionError:
        return AppError(
          AppErrorKind.network,
          'Could not connect to the server. Check the address, the port and your network.',
          statusCode: status,
          cause: exception,
        );
      case DioExceptionType.cancel:
        return AppError(
          AppErrorKind.cancelled,
          'The request was cancelled.',
          cause: exception,
        );
      case DioExceptionType.badResponse:
        return AppError.fromStatus(status ?? 0, serverMessage, exception);
      case DioExceptionType.unknown:
        final cause = exception.error;
        if (cause is AppError) return cause;
        if (cause is HandshakeException ||
            cause is TlsException ||
            cause is CertificateException) {
          return AppError(
            AppErrorKind.tls,
            'The TLS handshake failed. Enable "Trust self-signed certificate" '
            'for this server if it uses Portainer\'s default certificate.',
            statusCode: status,
            cause: exception,
          );
        }
        if (cause is SocketException) {
          return AppError(
            AppErrorKind.network,
            'Could not connect to the server. Check the address, the port and your network.',
            statusCode: status,
            cause: exception,
          );
        }
        return AppError(
          AppErrorKind.unknown,
          serverMessage ?? exception.message ?? 'Unexpected error.',
          statusCode: status,
          cause: exception,
        );
    }
  }

  factory AppError.fromStatus(int status, String? serverMessage,
      [Object? cause]) {
    if (status == 400 || status == 422) {
      // POST /api/auth answers 422 "Invalid credentials" for a wrong login.
      final invalidLogin = serverMessage == 'Invalid credentials';
      return AppError(
        invalidLogin ? AppErrorKind.auth : AppErrorKind.validation,
        invalidLogin
            ? 'Invalid username or password.'
            : (serverMessage ?? 'The server rejected the request.'),
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 401) {
      return AppError(
        AppErrorKind.auth,
        serverMessage == null || serverMessage.contains('JWT')
            ? 'The server did not accept the login or access token.'
            : serverMessage,
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 403) {
      return AppError(
        AppErrorKind.forbidden,
        serverMessage ?? 'Your Portainer user is not allowed to do this.',
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 404) {
      return AppError(
        AppErrorKind.notFound,
        serverMessage ?? 'The object no longer exists on the server.',
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 405 || status == 501) {
      return AppError(
        AppErrorKind.unsupported,
        serverMessage ??
            'This feature is not available on this Portainer version.',
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 409) {
      return AppError(
        AppErrorKind.conflict,
        serverMessage ??
            'The server refused because of the current state. Try again in a moment.',
        statusCode: status,
        cause: cause,
      );
    }
    if (status == 504 || status == 524) {
      // A proxy (524 is Cloudflare's) gave up waiting; Portainer carries on.
      return AppError(
        AppErrorKind.timeout,
        'The proxy in front of the server stopped waiting for an answer. '
        'Portainer may still be working on it.',
        statusCode: status,
        cause: cause,
      );
    }
    if (status >= 500) {
      return AppError(
        AppErrorKind.server,
        serverMessage ?? 'The server reported an internal error.',
        statusCode: status,
        cause: cause,
      );
    }
    return AppError(
      AppErrorKind.unknown,
      serverMessage ?? 'Unexpected server response (HTTP $status).',
      statusCode: status,
      cause: cause,
    );
  }

  /// Portainer errors are `{"message", "details"}`; Docker proxy errors are
  /// `{"message"}`. The details are appended when they add something.
  static String? serverMessageOf(Object? data) {
    if (data is Map) {
      final message = data['message'];
      final details = data['details'];
      if (message is String && message.trim().isNotEmpty) {
        final text = message.trim();
        if (details is String &&
            details.trim().isNotEmpty &&
            details.trim() != 'Unauthorized' &&
            !text.contains(details.trim())) {
          return '$text: ${details.trim()}';
        }
        return text;
      }
    }
    if (data is String &&
        data.trim().isNotEmpty &&
        data.length < 500 &&
        // A proxy's HTML error page is not a message.
        !data.trimLeft().startsWith('<')) {
      return data.trim();
    }
    return null;
  }

  @override
  String toString() => 'AppError(${kind.name}, status: $statusCode, $message)';
}
