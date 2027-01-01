import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import 'container_updater.dart';
import 'image_updates.dart';

enum ContainerAction {
  start('Start', Icons.play_arrow),
  stop('Stop', Icons.stop),
  restart('Restart', Icons.restart_alt),
  pause('Pause', Icons.pause),
  unpause('Resume', Icons.play_circle_outline),
  kill('Kill', Icons.dangerous_outlined),
  remove('Remove', Icons.delete_outline);

  const ContainerAction(this.label, this.icon);

  final String label;
  final IconData icon;

  String get progressive => switch (this) {
        start => 'Starting',
        stop => 'Stopping',
        restart => 'Restarting',
        pause => 'Pausing',
        unpause => 'Resuming',
        kill => 'Killing',
        remove => 'Removing',
      };

  String get past => switch (this) {
        start => 'started',
        stop => 'stopped',
        restart => 'restarted',
        pause => 'paused',
        unpause => 'resumed',
        kill => 'killed',
        remove => 'removed',
      };

  /// Which actions make sense in a given state.
  static List<ContainerAction> forState(String state) => switch (state) {
        'running' => [stop, restart, pause, kill, remove],
        'paused' => [unpause, stop, kill, remove],
        'restarting' => [stop, kill, remove],
        _ => [start, remove],
      };
}

/// Minimal description of a target, shared by the list and detail screens.
class ContainerRef {
  const ContainerRef({
    required this.id,
    required this.name,
    required this.isPortainer,
  });

  final String id;
  final String name;
  final bool isPortainer;
}

/// Confirms (when needed) and runs [action] on [targets].
/// Returns true when every target succeeded.
Future<bool> performContainerAction(
  BuildContext context,
  WidgetRef ref,
  ContainerAction action,
  List<ContainerRef> targets,
) async {
  if (targets.isEmpty) return false;
  final names = targets.length == 1
      ? '"${targets.first.name}"'
      : '${targets.length} containers';
  final touchesPortainer = targets.any((target) => target.isPortainer);
  final disruptive = action == ContainerAction.stop ||
      action == ContainerAction.kill ||
      action == ContainerAction.remove ||
      action == ContainerAction.pause ||
      action == ContainerAction.restart;

  var force = false;
  var removeVolumes = false;

  if (touchesPortainer && disruptive) {
    final ok = await confirmAction(
      context,
      title: 'This is Portainer itself',
      message:
          '${action.label} will cut off this app (and the Portainer web UI) '
          'from the server. You will need shell access to the host to bring '
          'Portainer back. Continue?',
      confirmLabel: action.label,
      destructive: true,
    );
    if (!ok || !context.mounted) return false;
  }

  if (action == ContainerAction.remove) {
    final result = await showDialog<(bool, bool)>(
      context: context,
      builder: (context) => _RemoveDialog(names: names),
    );
    if (result == null || !context.mounted) return false;
    (force, removeVolumes) = result;
  } else if (action == ContainerAction.kill ||
      (targets.length > 1 && action != ContainerAction.start)) {
    final ok = await confirmAction(
      context,
      title: '${action.label} $names?',
      message: action == ContainerAction.kill
          ? 'Kill sends SIGKILL; the process gets no chance to shut down cleanly.'
          : 'This applies to all selected containers.',
      confirmLabel: action.label,
      destructive: action == ContainerAction.kill,
    );
    if (!ok || !context.mounted) return false;
  }

  final env = await ref.read(activeEnvironmentProvider.future);
  final connection = await ref.read(activeConnectionProvider.future);
  if (env == null || connection == null || !context.mounted) return false;
  final docker = connection.api.docker(env.id);

  Future<void> one(ContainerRef target) => switch (action) {
        ContainerAction.start => docker.startContainer(target.id),
        ContainerAction.stop => docker.stopContainer(target.id),
        ContainerAction.restart => docker.restartContainer(target.id),
        ContainerAction.pause => docker.pauseContainer(target.id),
        ContainerAction.unpause => docker.unpauseContainer(target.id),
        ContainerAction.kill => docker.killContainer(target.id),
        ContainerAction.remove => docker.removeContainer(
            target.id,
            force: force,
            removeVolumes: removeVolumes,
          ),
      };

  final failures = <String>[];
  final ok = await runAction(
    context,
    ref,
    () async {
      for (final target in targets) {
        try {
          await one(target);
        } catch (error) {
          if (targets.length == 1) rethrow;
          failures.add(target.name);
        }
      }
      if (failures.isNotEmpty) {
        throw Exception(
          '${action.label} failed for ${failures.join(', ')}.',
        );
      }
    },
    progress: '${action.progressive} $names…',
    success: targets.length == 1
        ? '${targets.first.name} ${action.past}.'
        : '${targets.length} containers ${action.past}.',
  );
  return ok;
}

class _RemoveDialog extends StatefulWidget {
  const _RemoveDialog({required this.names});

  final String names;

  @override
  State<_RemoveDialog> createState() => _RemoveDialogState();
}

class _RemoveDialogState extends State<_RemoveDialog> {
  bool _force = false;
  bool _volumes = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Remove ${widget.names}?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _force,
            onChanged: (value) => setState(() => _force = value ?? false),
            title: const Text('Force'),
            subtitle: const Text('Kill running containers first'),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _volumes,
            onChanged: (value) => setState(() => _volumes = value ?? false),
            title: const Text('Remove anonymous volumes'),
            subtitle: const Text('Named volumes are kept'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: () => Navigator.of(context).pop((_force, _volumes)),
          child: const Text('Remove'),
        ),
      ],
    );
  }
}

Future<void> renameContainer(
  BuildContext context,
  WidgetRef ref,
  ContainerRef target,
) async {
  final name = await promptText(
    context,
    title: 'Rename container',
    initialValue: target.name,
    label: 'New name',
  );
  if (name == null || name == target.name || !context.mounted) return;
  final env = await ref.read(activeEnvironmentProvider.future);
  final connection = await ref.read(activeConnectionProvider.future);
  if (env == null || connection == null || !context.mounted) return;
  await runAction(
    context,
    ref,
    () => connection.api.docker(env.id).renameContainer(target.id, name),
    success: 'Renamed to $name.',
  );
}

/// Recreates with the same configuration; returns the new container id, or
/// null when there is none yet: with a pull, the updates page takes over.
Future<String?> recreateContainer(
  BuildContext context,
  WidgetRef ref,
  ContainerRef target,
) async {
  final pull = await showDialog<bool>(
    context: context,
    builder: (context) {
      var pullImage = true;
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Recreate "${target.name}"?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The container is removed and created again with the same '
                'settings. Data outside volumes is lost.',
              ),
              if (target.isPortainer)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'This is Portainer itself: the app will lose its '
                    'connection while it restarts.',
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: pullImage,
                onChanged: (value) =>
                    setState(() => pullImage = value ?? false),
                title: const Text('Pull latest image'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(pullImage),
              child: const Text('Recreate'),
            ),
          ],
        ),
      );
    },
  );
  if (pull == null || !context.mounted) return null;
  if (pull && !target.isPortainer) {
    startUpdates(context, ref, [target.id], replacePage: true);
    return null;
  }
  final env = await ref.read(activeEnvironmentProvider.future);
  final connection = await ref.read(activeConnectionProvider.future);
  if (env == null || connection == null || !context.mounted) return null;
  String? newId;
  final status = ValueNotifier<String?>(null);
  await runAction(
    context,
    ref,
    () async {
      newId = await ContainerUpdater(connection.api.docker(env.id)).recreate(
        target.id,
        pullImage: pull,
        onStatus: (text) => status.value = text,
      );
    },
    status: status,
    progress: pull ? 'Pulling image and recreating…' : 'Recreating…',
    success: '${target.name} recreated.',
  );
  return newId;
}
