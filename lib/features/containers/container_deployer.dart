import '../../core/errors.dart';
import '../../core/http_client.dart';
import '../../data/api/docker_api.dart';
import '../../data/models/models.dart';
import 'container_form.dart';

class DeployedContainer {
  const DeployedContainer(this.id, {this.note});

  final String id;

  /// Something the user should know although the deploy worked.
  final String? note;
}

/// Creates a container from a [ContainerForm]; when the form edits an existing
/// container under its own name, replaces that one.
///
/// Replacing never leaves nothing behind: the original is only renamed at
/// first, keeps running until the new container has been created, and is
/// removed only once the new one runs. On any failure before that it gets its
/// name back and is started again.
class ContainerDeployer {
  ContainerDeployer(this.docker, {this.settle = const Duration(seconds: 3)});

  final DockerApi docker;

  /// How long a replacement has to stay up before the original is removed.
  final Duration settle;

  static final RegExp _connectionImages = RegExp(
    r'cloudflared|nginx|traefik|caddy|haproxy|\bswag\b|tailscale|headscale|'
    r'wireguard|wg-easy|zerotier|gluetun|pangolin|\bnewt\b|\bfrp|openvpn',
    caseSensitive: false,
  );

  /// Containers the app may be connected through. Stopping one from outside
  /// cuts the app off before it can start the replacement.
  static bool mayCarryConnection(ContainerDetails container) =>
      _connectionImages.hasMatch('${container.image} ${container.name}');

  static final RegExp _nameServers = RegExp(
    r'adguard|pi-?hole|technitium|unbound|dnsmasq|coredns|bind9|blocky',
    caseSensitive: false,
  );

  /// Containers that other downloads on the server may need to look up names.
  static bool mayResolveNames(ContainerDetails container) =>
      _nameServers.hasMatch('${container.image} ${container.name}');

  Future<DeployedContainer> deploy(
    ContainerForm form, {
    ContainerDetails? source,
    void Function(String status)? onStatus,
  }) async {
    if (source != null && form.name == source.name) {
      return _replace(form, source, onStatus);
    }
    final plan = source == null
        ? ContainerPlan(form.toCreateBody(), const [])
        : form.toPlan(source: source, replacing: false);
    onStatus?.call('Creating…');
    final id = await docker.createContainer(
      plan.body,
      name: form.name.isEmpty ? null : form.name,
    );
    try {
      await _connect(id, plan);
      if (form.startAfterCreate) {
        onStatus?.call('Starting…');
        await docker.startContainer(id);
      }
    } catch (_) {
      // Don't leave half a copy behind; it would block the next try's name.
      if (source != null) await _quietly(() => _remove(id));
      rethrow;
    }
    return DeployedContainer(id);
  }

  Future<DeployedContainer> _replace(
    ContainerForm form,
    ContainerDetails source,
    void Function(String status)? onStatus,
  ) async {
    // The form may have been open for a while.
    final original = await docker.inspectContainer(source.id);
    if (original.name != source.name) {
      throw AppError(
        AppErrorKind.conflict,
        'This container is called ${original.name} now. Open it again before '
        'editing it.',
      );
    }
    final plan = form.toPlan(
      source: source,
      current: original,
      replacing: true,
    );
    final parked =
        '${source.name}-old-${DateTime.now().millisecondsSinceEpoch ~/ 1000}';

    onStatus?.call('Creating the new container…');
    String? newId;
    var stopped = false;
    try {
      await docker.renameContainer(original.id, parked);
      newId = await docker.createContainer(plan.body, name: source.name);
      await _connect(newId, plan);
      if (original.running) {
        // Both can't hold the same ports, addresses and data.
        onStatus?.call('Stopping the old container…');
        stopped = true;
        await docker.stopContainer(original.id);
      }
      if (form.startAfterCreate) {
        onStatus?.call('Starting the new container…');
        await docker.startContainer(newId);
        await _checkStaysUp(newId);
      }
    } catch (error) {
      onStatus?.call('Putting the old container back…');
      final outcome = await _restore(
        original,
        parked: parked,
        newId: newId,
        stopped: stopped,
      );
      final cause = mapError(error);
      throw AppError(
        cause.kind,
        '${_sentence(cause.message)} $outcome',
        statusCode: cause.statusCode,
        cause: error,
      );
    }

    onStatus?.call('Removing the old container…');
    try {
      await _remove(original.id);
    } catch (_) {
      return DeployedContainer(
        newId,
        note: 'Container replaced. The old one is still there as $parked; '
            'remove it when you like.',
      );
    }
    return DeployedContainer(newId, note: 'Container replaced.');
  }

  static String _sentence(String text) {
    final value = text.trim();
    return value.endsWith('.') || value.isEmpty ? value : '$value.';
  }

  Future<void> _connect(String id, ContainerPlan plan) async {
    for (final network in plan.networks) {
      await docker.connectNetwork(
        network.reference,
        id,
        endpoint: network.endpoint,
      );
    }
  }

  /// "Started" only means the process was launched. One that ends with an
  /// error at once, or keeps restarting, is a failed start.
  Future<void> _checkStaysUp(String id) async {
    await Future<void>.delayed(settle);
    final ContainerDetails details;
    try {
      details = await docker.inspectContainer(id);
    } catch (_) {
      return; // It did start; not being able to look is no reason to undo.
    }
    final failed = details.restarting ||
        details.restartCount > 0 ||
        (!details.running && details.exitCode != 0);
    if (!failed) return;
    throw AppError(
      AppErrorKind.server,
      'The new container stopped right after starting '
      '(exit code ${details.exitCode}).',
    );
  }

  /// Removes a container; one that is already gone counts as removed.
  Future<void> _remove(String id) async {
    try {
      await docker.removeContainer(id, force: true);
    } on AppError catch (error) {
      if (!error.isNotFound) rethrow;
    }
  }

  static Future<bool> _quietly(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Undoes a failed replacement as far as possible and says in words where
  /// that leaves the original. Every step runs even if the one before failed.
  Future<String> _restore(
    ContainerDetails original, {
    required String parked,
    required String? newId,
    required bool stopped,
  }) async {
    var replacement = newId;
    if (replacement == null) {
      // Creating may have worked although its answer never came. The name was
      // free a moment ago, so whatever has it now is that container.
      await _quietly(() async {
        final match = (await docker.containers())
            .where((c) => c.name == original.name && c.id != original.id);
        if (match.isNotEmpty) replacement = match.first.id;
      });
    }
    final leftover = replacement;
    if (leftover != null) await _quietly(() => _remove(leftover));

    // Docker deletes a --rm container as soon as it stops.
    if (stopped && asBool(original.hostConfig['AutoRemove'])) {
      final again = await _quietly(() async {
        await _quietly(() => _remove(original.id));
        final plan = ContainerForm.fromDetails(original)
            .toPlan(source: original, replacing: true);
        final id = await docker.createContainer(plan.body, name: original.name);
        await _connect(id, plan);
        await docker.startContainer(id);
      });
      return again
          ? 'The original was created again with its old settings and is '
              'running.'
          : 'The original removes itself when it stops, and could not be '
              'created again.';
    }

    final renamed = await _quietly(() async {
      final now = await docker.inspectContainer(original.id);
      if (now.name != original.name) {
        await docker.renameContainer(original.id, original.name);
      }
    });
    var started = true;
    if (stopped) {
      started = await _quietly(() => docker.startContainer(original.id));
      if (started && original.paused) {
        await _quietly(() => docker.pauseContainer(original.id));
      }
    }
    if (renamed && started) {
      return stopped
          ? 'The original container is back and running.'
          : 'The original container is unchanged.';
    }
    final name = renamed ? original.name : parked;
    return started
        ? 'The original container is still there, named $name.'
        : 'The original container is still there as $name, but could not be '
            'started again. Start it from the container list.';
  }
}
