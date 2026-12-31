import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/auto_refresh.dart';
import '../../widgets/form_fields.dart';
import '../../widgets/state_chip.dart';
import '../containers/container_actions.dart';
import '../containers/image_updates.dart';
import 'stacks_screen.dart';

class StackDetailScreen extends ConsumerWidget {
  const StackDetailScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stack = ref.watch(stackDetailsProvider(id));
    return Scaffold(
      appBar: AppBar(
        title: Text(stack.value?.name ?? 'Stack'),
        actions: [
          if (stack.value != null) _Menu(stack: stack.value!),
        ],
      ),
      body: AutoRefresh(
        providers: [stackDetailsProvider(id), containersProvider],
        // Deploys finish after the API call returns; follow them closely.
        interval:
            stack.value?.deploying ?? false ? const Duration(seconds: 2) : null,
        child: RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(stackDetailsProvider(id));
            ref.invalidate(stackFileProvider(id));
            ref.invalidate(containersProvider);
          },
          child: AsyncView<PortainerStack>(
            value: stack,
            onRetry: () => ref.invalidate(stackDetailsProvider(id)),
            builder: (context, stack) => _Body(stack: stack),
          ),
        ),
      ),
    );
  }
}

Future<void> _stackAction(
  BuildContext context,
  WidgetRef ref,
  PortainerStack stack,
  String action,
) async {
  final env = await requireEnvironmentFor(ref);
  if (!context.mounted) return;
  final api = env.api;
  switch (action) {
    case 'start':
      await runAction(
        context,
        ref,
        () => api.startStack(stack.id, environmentId: stack.endpointId),
        progress: 'Starting ${stack.name}…',
        success: '${stack.name} started.',
      );
    case 'stop':
      final ok = await confirmAction(
        context,
        title: 'Stop ${stack.name}?',
        message: 'All containers of this stack are stopped and removed. '
            'Volumes are kept, and Start brings them back.',
        confirmLabel: 'Stop',
      );
      if (!ok || !context.mounted) return;
      await runAction(
        context,
        ref,
        () => api.stopStack(stack.id, environmentId: stack.endpointId),
        progress: 'Stopping ${stack.name}…',
        success: '${stack.name} stopped.',
      );
    case 'redeploy-git':
      final pull = await _askPull(context, 'Pull and redeploy from Git?');
      if (pull == null || !context.mounted) return;
      await runAction(
        context,
        ref,
        () async {
          // The page may be older than the stack's settings.
          final latest = await api.stack(stack.id);
          await api.redeployGitStack(
            latest.id,
            environmentId: latest.endpointId,
            reference: (latest.gitConfig ?? stack.gitConfig!).referenceName,
            env: latest.env,
            pullImage: pull,
            prune: latest.prune,
          );
        },
        progress: 'Pulling the repository and redeploying…',
        success: '${stack.name} redeployed.',
      );
    case 'redeploy':
      final pull = await _askPull(context, 'Redeploy ${stack.name}?');
      if (pull == null || !context.mounted) return;
      await runAction(
        context,
        ref,
        () async {
          final latest = await fetchStackSnapshot(api, stack.id);
          await api.updateStack(
            stack.id,
            environmentId: latest.stack.endpointId,
            composeFile: latest.composeFile,
            env: latest.stack.env,
            pullImage: pull,
            prune: latest.stack.prune,
          );
        },
        progress: pull ? 'Pulling images and redeploying…' : 'Redeploying…',
        success: '${stack.name} redeployed.',
      );
    case 'delete':
      final ok = await confirmAction(
        context,
        title: 'Delete ${stack.name}?',
        message: 'The stack and its containers are removed. Named volumes '
            'are kept.',
        confirmLabel: 'Delete',
        destructive: true,
      );
      if (!ok || !context.mounted) return;
      final done = await runAction(
        context,
        ref,
        () => api.deleteStack(stack.id, environmentId: stack.endpointId),
        progress: 'Deleting ${stack.name}…',
        success: '${stack.name} deleted.',
      );
      if (done && context.mounted) context.pop();
    case 'webhook':
      final hook = stack.webhookId;
      if (hook == null) return;
      await runAction(
        context,
        ref,
        () => api.triggerStackWebhook(hook),
        success: 'Webhook triggered; the stack redeploys in the background.',
      );
  }
  ref.invalidate(stackDetailsProvider(stack.id));
}

Future<bool?> _askPull(BuildContext context, String title) {
  return showDialog<bool>(
    context: context,
    builder: (context) {
      var pull = true;
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(title),
          content: CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: pull,
            onChanged: (value) => setState(() => pull = value ?? false),
            title: const Text('Re-pull images'),
            subtitle: const Text('Fetch newer versions of every image first.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(pull),
              child: const Text('Redeploy'),
            ),
          ],
        ),
      );
    },
  );
}

class _Menu extends ConsumerWidget {
  const _Menu({required this.stack});

  final PortainerStack stack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      onSelected: (value) {
        if (value == 'edit') {
          context.push('/stacks/${stack.id}/edit');
        } else {
          _stackAction(context, ref, stack, value);
        }
      },
      itemBuilder: (context) => [
        if (!stack.isGit)
          const PopupMenuItem(value: 'edit', child: Text('Edit')),
        if (stack.isGit)
          const PopupMenuItem(
              value: 'edit', child: Text('Environment variables')),
        stack.isGit
            ? const PopupMenuItem(
                value: 'redeploy-git', child: Text('Pull & redeploy'))
            : const PopupMenuItem(value: 'redeploy', child: Text('Redeploy')),
        if (stack.isActive)
          const PopupMenuItem(value: 'stop', child: Text('Stop'))
        else
          const PopupMenuItem(value: 'start', child: Text('Start')),
        if (stack.webhookId != null)
          const PopupMenuItem(value: 'webhook', child: Text('Trigger webhook')),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    );
  }
}

class _Body extends ConsumerWidget {
  const _Body({required this.stack});

  final PortainerStack stack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final containers = (ref.watch(containersProvider).value ?? const [])
        .where((c) => c.composeProject == stack.name)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final file = ref.watch(stackFileProvider(stack.id));
    final api = ref.watch(activeConnectionProvider).value?.api;
    final updates = ref.watch(containersWithUpdatesProvider);
    final outdated = containers.where((c) => updates.contains(c.id)).length;
    final hook = stack.webhookId;

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (stack.lastError != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: InlineError(message: stack.lastError!),
          ),
        Card(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    StateChip(
                      label: stack.statusLabel.toLowerCase(),
                      tone: stackTone(stack),
                    ),
                    const SizedBox(width: 8),
                    if (stack.deploying)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (stack.isActive)
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _stackAction(context, ref, stack, 'stop'),
                        icon: const Icon(Icons.stop, size: 18),
                        label: const Text('Stop'),
                      )
                    else
                      FilledButton.tonalIcon(
                        onPressed: () =>
                            _stackAction(context, ref, stack, 'start'),
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: const Text('Start'),
                      ),
                    FilledButton.tonalIcon(
                      onPressed: () => _stackAction(context, ref, stack,
                          stack.isGit ? 'redeploy-git' : 'redeploy'),
                      icon: const Icon(Icons.system_update_alt, size: 18),
                      label: Text(stack.isGit ? 'Pull & redeploy' : 'Redeploy'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => context.push('/stacks/${stack.id}/edit'),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: Text(stack.isGit ? 'Variables' : 'Edit'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (outdated > 0)
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: StateTone.warn.background(theme.colorScheme),
            child: ListTile(
              leading: Icon(
                Icons.system_update_alt,
                color: StateTone.warn.foreground(theme.colorScheme),
              ),
              title: Text(outdated == 1
                  ? '1 container has a newer image'
                  : '$outdated containers have newer images'),
              subtitle: const Text('Redeploy with "Re-pull images" on.'),
              trailing: FilledButton(
                onPressed: () => _stackAction(context, ref, stack,
                    stack.isGit ? 'redeploy-git' : 'redeploy'),
                child: const Text('Update'),
              ),
            ),
          ),
        SectionCard(
          title: 'Containers',
          subtitle: '${containers.where((c) => c.isRunning).length} of '
              '${containers.length} running',
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          children: [
            if (containers.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('No containers. Start the stack to create them.'),
              ),
            for (final c in containers)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: StateDot(tone: stateTone(c.state, health: c.health)),
                minLeadingWidth: 12,
                title: Row(
                  children: [
                    Flexible(child: Text(c.composeService ?? c.name)),
                    if (updates.contains(c.id)) ...[
                      const SizedBox(width: 6),
                      const UpdateBadge(),
                    ],
                  ],
                ),
                subtitle: Text('${c.image} · ${c.status}'),
                trailing: IconButton(
                  icon: const Icon(Icons.more_vert),
                  onPressed: () => _containerMenu(context, ref, c),
                ),
                onTap: () => context.push('/containers/${c.id}'),
              ),
          ],
        ),
        if (stack.isGit)
          SectionCard(
            title: 'Git',
            children: [
              InfoRow(label: 'Repository', value: stack.gitConfig!.url),
              InfoRow(
                  label: 'Reference', value: stack.gitConfig!.referenceName),
              InfoRow(
                  label: 'Compose path',
                  value: stack.gitConfig!.configFilePath),
              if (stack.gitConfig!.configHash.isNotEmpty)
                InfoRow(
                  label: 'Commit',
                  value: shortId(stack.gitConfig!.configHash, length: 10),
                  monospace: true,
                ),
            ],
          ),
        if (hook != null && api != null)
          SectionCard(
            title: 'Webhook',
            subtitle: 'POST to this URL to redeploy (e.g. from CI).',
            children: [
              SelectableText(api.stackWebhookUrl(hook), style: AppTheme.mono),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(
                        ClipboardData(text: api.stackWebhookUrl(hook)));
                    if (context.mounted) {
                      showMessage(context, 'Webhook URL copied.');
                    }
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy'),
                ),
              ),
            ],
          ),
        SectionCard(
          title: 'Details',
          children: [
            InfoRow(label: 'ID', value: '${stack.id}'),
            InfoRow(label: 'Compose file', value: stack.entryPoint),
            if (stack.created != null)
              InfoRow(
                label: 'Created',
                value: '${formatDateTime(stack.created)}'
                    '${stack.createdBy == null ? '' : ' by ${stack.createdBy}'}',
              ),
            if (stack.updated != null)
              InfoRow(
                label: 'Updated',
                value: '${formatDateTime(stack.updated)}'
                    '${stack.updatedBy == null ? '' : ' by ${stack.updatedBy}'}',
              ),
          ],
        ),
        if (stack.env.isNotEmpty)
          SectionCard(
            title: 'Environment variables',
            children: [
              for (final variable in stack.env)
                InfoRow(
                    label: variable.name,
                    value: variable.value,
                    monospace: true),
            ],
          ),
        SectionCard(
          title: 'Compose file',
          children: [
            file.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text(
                error.toString(),
                style: TextStyle(color: theme.colorScheme.error),
              ),
              data: (text) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SelectableText(text, style: AppTheme.mono),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _containerMenu(
    BuildContext context,
    WidgetRef ref,
    ContainerSummary c,
  ) async {
    final action = await showModalBottomSheet<ContainerAction>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final action in ContainerAction.forState(c.state))
              ListTile(
                leading: Icon(action.icon),
                title: Text(action.label),
                onTap: () => Navigator.of(context).pop(action),
              ),
          ],
        ),
      ),
    );
    if (action == null || !context.mounted) return;
    await performContainerAction(context, ref, action, [
      ContainerRef(id: c.id, name: c.name, isPortainer: c.isPortainer),
    ]);
  }
}

/// A compose project started outside Portainer: containers only.
class ExternalStackScreen extends ConsumerWidget {
  const ExternalStackScreen({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final containers = ref.watch(containersProvider);
    return Scaffold(
      appBar: AppBar(title: Text(name)),
      body: AutoRefresh(
        providers: [containersProvider],
        child: AsyncView<List<ContainerSummary>>(
          value: containers,
          onRetry: () => ref.invalidate(containersProvider),
          builder: (context, all) {
            final list = all.where((c) => c.composeProject == name).toList()
              ..sort((a, b) => a.name.compareTo(b.name));
            final refs = [
              for (final c in list)
                ContainerRef(
                    id: c.id, name: c.name, isPortainer: c.isPortainer),
            ];
            return ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Text(
                    'This compose project was started outside Portainer, so its '
                    'compose file is not available here. You can still control '
                    'its containers.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final action in const [
                        ContainerAction.start,
                        ContainerAction.stop,
                        ContainerAction.restart,
                      ])
                        FilledButton.tonalIcon(
                          onPressed: refs.isEmpty
                              ? null
                              : () => performContainerAction(
                                  context, ref, action, refs),
                          icon: Icon(action.icon, size: 18),
                          label: Text('${action.label} all'),
                        ),
                    ],
                  ),
                ),
                for (final c in list)
                  ListTile(
                    leading:
                        StateDot(tone: stateTone(c.state, health: c.health)),
                    minLeadingWidth: 12,
                    title: Text(c.composeService ?? c.name),
                    subtitle: Text('${c.image} · ${c.status}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/containers/${c.id}'),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
