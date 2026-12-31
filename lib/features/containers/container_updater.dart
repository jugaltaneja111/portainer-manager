import 'package:dio/dio.dart';

import '../../core/errors.dart';
import '../../data/api/docker_api.dart';
import '../../data/models/models.dart';

/// Recreates a container through Portainer, optionally on a freshly pulled
/// image, without ever calling a slow pull a failure.
///
/// The image is pulled first, as a stream with progress and no overall time
/// limit; the recreate itself then takes seconds. When the answer to the
/// recreate still doesn't arrive in time, Portainer has carried on, so the
/// container list decides what happened.
class ContainerUpdater {
  ContainerUpdater(
    this.docker, {
    this.pollInterval = const Duration(seconds: 3),
    this.pollFor = const Duration(minutes: 5),
  });

  final DockerApi docker;
  final Duration pollInterval;
  final Duration pollFor;

  /// Returns the new container's id.
  Future<String> recreate(
    String id, {
    required bool pullImage,
    void Function(String status)? onStatus,
  }) async {
    final details = await docker.inspectContainer(id);
    // The list shows a bare id once a tag has moved; inspect has the name.
    final reference = details.image;
    final name = details.name;

    var portainerPulls = false;
    if (pullImage) {
      onStatus?.call('Pulling $reference…');
      portainerPulls = !await _pull(reference, onStatus);
    }
    onStatus?.call(
      portainerPulls
          ? 'Pulling $reference and recreating $name…'
          : 'Recreating $name…',
    );
    try {
      final created = await docker.recreateContainer(
        details.id,
        pullImage: portainerPulls,
      );
      return created.id;
    } on AppError catch (error) {
      if (!_outcomeUnknown(error)) rethrow;
      onStatus?.call('Waiting for Portainer to finish $name…');
      final timedOut = error.kind == AppErrorKind.timeout;
      final newId = await _waitForReplacement(
        name: name,
        oldId: details.id,
        // A lost connection may never have reached Portainer.
        limit: timedOut || pollFor < const Duration(seconds: 30)
            ? pollFor
            : const Duration(seconds: 30),
      );
      if (newId != null) return newId;
      if (!timedOut) rethrow;
      throw AppError(
        AppErrorKind.timeout,
        'Portainer is still working on $name. It carries on without the app; '
        'check the container again in a few minutes.',
        cause: error,
      );
    }
  }

  /// False when the registry refused or the connection broke, and Portainer
  /// should pull by itself, with whatever login it picks. Any other failure is
  /// thrown: nothing has touched the container yet.
  Future<bool> _pull(
    String reference,
    void Function(String status)? onStatus,
  ) async {
    final registryId = await docker.registryIdFor(reference);
    try {
      await for (final progress in docker.pullImage(
        reference,
        cancelToken: CancelToken(),
        registryId: registryId,
      )) {
        final failure = progress.error;
        if (failure != null) throw AppError(AppErrorKind.server, failure);
        final fraction = progress.fraction;
        onStatus?.call(
          fraction == null
              ? 'Pulling $reference…'
              : 'Pulling $reference… ${(fraction * 100).round()}%',
        );
      }
      return true;
    } catch (error) {
      // Anything but an AppError is the stream breaking off, for example
      // because the phone locked. Portainer can pull without the app.
      if (error is! AppError || error.isOffline || _registryRefused(error)) {
        return false;
      }
      throw AppError(
        error.kind,
        'Pulling $reference failed, so the container was left alone. '
        '${error.message}',
        statusCode: error.statusCode,
        cause: error,
      );
    }
  }

  static bool _registryRefused(AppError error) {
    if (error.kind == AppErrorKind.accessLogin) return false;
    final text = error.message.toLowerCase();
    return text.contains('denied') ||
        text.contains('unauthorized') ||
        text.contains('authentication') ||
        text.contains('no basic auth');
  }

  /// The request may have reached Portainer, but its answer was not seen.
  static bool _outcomeUnknown(AppError error) {
    final cause = error.cause;
    if (cause is DioException &&
        cause.type == DioExceptionType.connectionTimeout) {
      return false;
    }
    return error.kind == AppErrorKind.timeout ||
        error.kind == AppErrorKind.network;
  }

  /// Portainer renames the old container, starts the new one under the
  /// original name and removes the old one last.
  Future<String?> _waitForReplacement({
    required String name,
    required String oldId,
    required Duration limit,
  }) async {
    final watch = Stopwatch()..start();
    while (true) {
      try {
        final containers = await docker.containers();
        final oldGone = containers.every((c) => c.id != oldId);
        for (final container in containers) {
          if (oldGone && container.name == name) return container.id;
        }
      } on AppError {
        // Still unreachable; keep trying until the limit.
      }
      if (watch.elapsed >= limit) return null;
      await Future<void>.delayed(pollInterval);
    }
  }
}
