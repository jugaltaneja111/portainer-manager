import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/state_chip.dart';
import 'container_updater.dart';

/// How long a registry answer is trusted before it is asked again.
const Duration kImageUpdateTtl = Duration(minutes: 30);

class ImageUpdateCache {
  const ImageUpdateCache({
    this.references = const {},
    this.digests = const {},
    this.pending = 0,
  });

  /// Image reference per container id, for containers whose list entry only
  /// shows an image id (their tag moved to another image).
  final Map<String, String> references;

  /// Registry answer per image reference.
  final Map<String, RegistryDigest> digests;

  /// Registry checks in flight.
  final int pending;

  bool get checking => pending > 0;

  ImageUpdateCache copyWith({
    Map<String, String>? references,
    Map<String, RegistryDigest>? digests,
    int? pending,
  }) =>
      ImageUpdateCache(
        references: references ?? this.references,
        digests: digests ?? this.digests,
        pending: pending ?? this.pending,
      );
}

/// Asks the registry, through the active environment's Docker engine, for
/// the current digest of each image the containers use. Runs whenever the
/// container list loads; answers are cached for [kImageUpdateTtl], so the
/// list's auto-refresh doesn't hit the registry.
class ImageUpdateChecker extends StateNotifier<ImageUpdateCache> {
  ImageUpdateChecker(this._ref) : super(const ImageUpdateCache());

  final Ref _ref;
  final Set<String> _inFlight = {};

  static const int _parallel = 4;

  /// Checks what isn't cached (or everything with [force]).
  Future<void> check(List<ContainerSummary> containers,
      {bool force = false}) async {
    if (!_ref.read(settingsProvider).imageUpdateChecks) return;
    final connection = await _ref.read(activeConnectionProvider.future);
    final environment = await _ref.read(activeEnvironmentProvider.future);
    if (connection == null || environment == null || !mounted) return;
    final docker = connection.api.docker(environment.id);

    final references = <String>{};
    for (final container in containers) {
      var reference = container.image;
      if (looksLikeImageId(reference)) {
        final known = state.references[container.id];
        if (known == null) {
          try {
            final details = await docker.inspectContainer(container.id);
            if (!mounted) return;
            state = state.copyWith(references: {
              ...state.references,
              container.id: details.image,
            });
          } catch (_) {
            continue;
          }
        }
        reference = state.references[container.id] ?? reference;
      }
      if (!reference.contains('@') && !looksLikeImageId(reference)) {
        references.add(reference);
      }
    }

    final now = DateTime.now();
    final due = references.where((reference) {
      if (_inFlight.contains(reference)) return false;
      final cached = state.digests[reference];
      return force ||
          cached == null ||
          now.difference(cached.checkedAt) > kImageUpdateTtl;
    }).toList();
    if (due.isEmpty) return;

    _inFlight.addAll(due);
    state = state.copyWith(pending: state.pending + due.length);
    final queue = List.of(due);
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final reference = queue.removeLast();
        RegistryDigest answer;
        try {
          answer = RegistryDigest(
            digest: await docker.registryDigest(reference),
            checkedAt: DateTime.now(),
          );
        } catch (error) {
          answer = RegistryDigest(
            error: _describe(error),
            checkedAt: DateTime.now(),
          );
        }
        _inFlight.remove(reference);
        if (!mounted) return;
        state = state.copyWith(
          digests: {...state.digests, reference: answer},
          pending: state.pending - 1,
        );
      }
    }

    await Future.wait([
      for (var i = 0; i < _parallel && i < due.length; i++) worker(),
    ]);
  }

  static String _describe(Object error) {
    final message = error is AppError ? error.message : error.toString();
    final lower = message.toLowerCase();
    if (lower.contains('denied') ||
        lower.contains('unauthorized') ||
        lower.contains('authentication required')) {
      return 'The registry wants a login, and Portainer doesn\'t pass '
          'registry credentials to this check.';
    }
    return 'Registry check failed: $message';
  }
}

final imageUpdateCheckerProvider =
    StateNotifierProvider<ImageUpdateChecker, ImageUpdateCache>((ref) {
  // A fresh cache per server and environment.
  ref.watch(activeProfileProvider.select((profile) => profile?.id));
  ref.watch(activeEnvironmentProvider.select((env) => env.value?.id));
  final checker = ImageUpdateChecker(ref);
  ref.listen(containersProvider, (previous, next) {
    final containers = next.value;
    if (containers != null) unawaited(checker.check(containers));
  }, fireImmediately: true);
  ref.listen(
    settingsProvider.select((settings) => settings.imageUpdateChecks),
    (previous, enabled) {
      final containers = ref.read(containersProvider).value;
      if (enabled && containers != null) unawaited(checker.check(containers));
    },
  );
  return checker;
});

/// Update status per container id. Containers still being checked, and all
/// of them when checks are off, are missing.
final imageUpdatesProvider = Provider<Map<String, ImageUpdate>>((ref) {
  if (!ref.watch(settingsProvider.select((s) => s.imageUpdateChecks))) {
    return const {};
  }
  final cache = ref.watch(imageUpdateCheckerProvider);
  final containers = ref.watch(containersProvider).value;
  final images = ref.watch(imagesProvider).value;
  if (containers == null || images == null) return const {};
  final digestsById = {
    for (final image in images) image.id: image.repoDigests,
  };
  final result = <String, ImageUpdate>{};
  for (final container in containers) {
    final reference = looksLikeImageId(container.image)
        ? cache.references[container.id]
        : container.image;
    if (reference == null) continue;
    final update = evaluateImageUpdate(
      reference: reference,
      localDigests: digestsById[container.imageId] ?? const [],
      remote: cache.digests[reference],
    );
    if (update != null) result[container.id] = update;
  }
  return result;
});

/// Ids of the containers with an update available.
final containersWithUpdatesProvider = Provider<Set<String>>((ref) {
  final updates = ref.watch(imageUpdatesProvider);
  return {
    for (final entry in updates.entries)
      if (entry.value.isAvailable) entry.key,
  };
});

/// Re-asks the registry for every image, ignoring the cache.
Future<void> recheckImageUpdates(WidgetRef ref) async {
  final containers = await ref.read(containersProvider.future);
  await ref
      .read(imageUpdateCheckerProvider.notifier)
      .check(containers, force: true);
}

/// One line on the dashboard when containers have newer images.
class ImageUpdatesBanner extends ConsumerWidget {
  const ImageUpdatesBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(containersWithUpdatesProvider).length;
    if (count == 0) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: StateTone.warn.background(scheme),
      child: ListTile(
        leading: Icon(
          Icons.system_update_alt,
          color: StateTone.warn.foreground(scheme),
        ),
        title: Text(
          count == 1
              ? '1 container has an image update'
              : '$count containers have image updates',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.go('/containers?filter=updates'),
      ),
    );
  }
}

/// "Update" badge for list rows.
class UpdateBadge extends StatelessWidget {
  const UpdateBadge({super.key});

  @override
  Widget build(BuildContext context) =>
      const StateChip(label: 'update', tone: StateTone.warn);
}

/// Pulls the newest image and recreates [container] with the same settings.
/// Returns the new container id.
Future<String?> updateContainerImage(
  BuildContext context,
  WidgetRef ref, {
  required String id,
  required String name,
  required String image,
  required bool isPortainer,
  String? stack,
}) async {
  if (isPortainer) {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Portainer can\'t update itself'),
        content: const Text(
          'Recreating the Portainer container from inside Portainer stops '
          'it halfway. Update it from the host instead:\n\n'
          'docker pull portainer/portainer-ce:latest, then remove and '
          're-run the container with the same options.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    return null;
  }
  final ok = await confirmAction(
    context,
    title: 'Update "$name"?',
    message: 'Pulls the newest $image and recreates the container with the '
        'same settings. Anything stored outside volumes is lost.'
        '${stack == null ? '' : '\n\nIt belongs to stack "$stack"; the '
            'stack\'s other containers aren\'t touched.'}',
    confirmLabel: 'Update',
  );
  if (!ok || !context.mounted) return null;
  final env = await requireEnvironmentFor(ref);
  if (!context.mounted) return null;
  String? newId;
  final status = ValueNotifier<String?>(null);
  await runAction(
    context,
    ref,
    () async {
      newId = await ContainerUpdater(env.docker).recreate(
        id,
        pullImage: true,
        onStatus: (text) => status.value = text,
      );
    },
    progress: 'Pulling $image and recreating $name…',
    status: status,
    success: '$name updated.',
  );
  return newId;
}

/// Updates several containers one after another; Portainer itself is skipped.
Future<void> updateContainerImages(
  BuildContext context,
  WidgetRef ref,
  List<ContainerSummary> containers,
) async {
  final targets = containers.where((c) => !c.isPortainer).toList();
  final skipped = containers.length - targets.length;
  if (targets.isEmpty) {
    showMessage(context, 'Portainer can\'t update itself from the app.');
    return;
  }
  final ok = await confirmAction(
    context,
    title: 'Update ${targets.length} '
        '${targets.length == 1 ? 'container' : 'containers'}?',
    message: 'Each one pulls its newest image and is recreated with the same '
        'settings. Anything stored outside volumes is lost.\n\n'
        '${targets.map((c) => c.name).join(', ')}'
        '${skipped > 0 ? '\n\nPortainer itself is skipped: update it from '
            'the host.' : ''}',
    confirmLabel: 'Update',
  );
  if (!ok || !context.mounted) return;
  final env = await requireEnvironmentFor(ref);
  if (!context.mounted) return;
  final failures = <String>[];
  final unfinished = <String>[];
  final status = ValueNotifier<String?>(null);
  final updater = ContainerUpdater(env.docker);
  await runAction(
    context,
    ref,
    () async {
      for (final (index, container) in targets.indexed) {
        try {
          await updater.recreate(
            container.id,
            pullImage: true,
            onStatus: (text) =>
                status.value = '${index + 1} of ${targets.length}: $text',
          );
        } on AppError catch (error) {
          (error.kind == AppErrorKind.timeout ? unfinished : failures)
              .add(container.name);
        } catch (_) {
          failures.add(container.name);
        }
      }
      if (failures.isNotEmpty || unfinished.isNotEmpty) {
        throw AppError(
          AppErrorKind.unknown,
          [
            if (failures.isNotEmpty)
              'Update failed for ${failures.join(', ')}.',
            if (unfinished.isNotEmpty)
              'No answer in time for ${unfinished.join(', ')}; Portainer may '
                  'still be working on it.',
          ].join(' '),
        );
      }
    },
    status: status,
    progress: 'Updating ${targets.length} '
        '${targets.length == 1 ? 'container' : 'containers'}…',
    success: targets.length == 1
        ? '${targets.first.name} updated.'
        : '${targets.length} containers updated.',
  );
}
