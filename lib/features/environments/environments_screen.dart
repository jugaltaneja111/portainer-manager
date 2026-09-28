import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';
import 'environment_picker.dart';

final environmentGroupsProvider =
    serverData((ref, api) => api.environmentGroups());

final tagsProvider = serverData((ref, api) => api.tags());

class EnvironmentsScreen extends ConsumerWidget {
  const EnvironmentsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final environments = ref.watch(environmentsProvider);
    final active = ref.watch(activeEnvironmentProvider).value;
    final profile = ref.watch(activeProfileProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final groups = ref.watch(environmentGroupsProvider).value ?? const [];
    final tags = ref.watch(tagsProvider).value ?? const [];

    Future<void> refresh() async {
      ref.invalidate(environmentsProvider);
      ref.invalidate(environmentGroupsProvider);
      ref.invalidate(tagsProvider);
      await ref.read(environmentsProvider.future);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Environments'),
        actions: [
          IconButton(
            tooltip: 'Refresh snapshots',
            icon: const Icon(Icons.sync),
            onPressed: () async {
              final connection =
                  await ref.read(activeConnectionProvider.future);
              if (connection == null || !context.mounted) return;
              await runAction(
                context,
                ref,
                () => connection.api.snapshotAll(),
                progress: 'Refreshing snapshots…',
                success: 'Snapshots refreshed.',
              );
              ref.invalidate(environmentsProvider);
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: AsyncView(
          value: environments,
          onRetry: refresh,
          isEmpty: (list) => list.isEmpty,
          empty: const EmptyState(
            icon: Icons.hub_outlined,
            title: 'No environments',
            message: 'Add an environment in the Portainer web UI first.',
          ),
          builder: (context, list) => ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              for (final env in list)
                Card(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      EnvironmentTile(
                        environment: env,
                        selected: env.id == active?.id,
                        onTap: env.isSupported && profile != null
                            ? () => ref
                                .read(settingsProvider.notifier)
                                .setActiveEnvironment(profile.id, env.id)
                            : null,
                        trailing: isAdmin
                            ? PopupMenuButton<String>(
                                onSelected: (value) =>
                                    _onMenu(context, ref, env, value, groups),
                                itemBuilder: (context) => const [
                                  PopupMenuItem(
                                    value: 'rename',
                                    child: Text('Rename'),
                                  ),
                                  PopupMenuItem(
                                    value: 'public',
                                    child: Text('Set public IP / URL'),
                                  ),
                                  PopupMenuItem(
                                    value: 'group',
                                    child: Text('Move to group'),
                                  ),
                                  PopupMenuItem(
                                    value: 'snapshot',
                                    child: Text('Refresh snapshot'),
                                  ),
                                  PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Remove from Portainer'),
                                  ),
                                ],
                              )
                            : null,
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InfoRow(label: 'URL', value: env.url),
                            if (env.publicUrl != null)
                              InfoRow(
                                  label: 'Public IP', value: env.publicUrl!),
                            InfoRow(
                              label: 'Group',
                              value: groups
                                      .where((g) => g.id == env.groupId)
                                      .map((g) => g.name)
                                      .firstOrNull ??
                                  '#${env.groupId}',
                            ),
                            if (env.tagIds.isNotEmpty)
                              InfoRow(
                                label: 'Tags',
                                value: env.tagIds
                                    .map((id) =>
                                        tags
                                            .where((t) => t.id == id)
                                            .map((t) => t.name)
                                            .firstOrNull ??
                                        '#$id')
                                    .join(', '),
                              ),
                            if (env.snapshot != null) ...[
                              InfoRow(
                                label: 'Snapshot',
                                value: formatRelative(env.snapshot!.time),
                              ),
                              InfoRow(
                                label: 'Resources',
                                value:
                                    '${env.snapshot!.totalCpu} CPU · ${formatBytes(env.snapshot!.totalMemory)}',
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _onMenu(
    BuildContext context,
    WidgetRef ref,
    Environment env,
    String value,
    List<EnvironmentGroup> groups,
  ) async {
    final connection = await ref.read(activeConnectionProvider.future);
    if (connection == null || !context.mounted) return;
    final api = connection.api;
    Future<void> apply(Future<void> Function() action, String success) async {
      await runAction(context, ref, action, success: success);
      ref.invalidate(environmentsProvider);
    }

    switch (value) {
      case 'rename':
        final name = await promptText(
          context,
          title: 'Rename environment',
          initialValue: env.name,
          label: 'Name',
        );
        if (name == null || !context.mounted) return;
        await apply(
            () => api.updateEnvironment(env.id, name: name), 'Renamed.');
      case 'public':
        final url = await promptText(
          context,
          title: 'Public IP / URL',
          message: 'Used to build links to published ports.',
          initialValue: env.publicUrl,
          label: 'Host name or IP',
          required: false,
        );
        if (url == null || !context.mounted) return;
        await apply(
          () => api.updateEnvironment(env.id, publicUrl: url),
          'Saved.',
        );
      case 'group':
        final group = await showDialog<EnvironmentGroup>(
          context: context,
          builder: (context) => SimpleDialog(
            title: const Text('Move to group'),
            children: [
              for (final group in groups)
                SimpleDialogOption(
                  onPressed: () => Navigator.of(context).pop(group),
                  child: Text(group.name),
                ),
            ],
          ),
        );
        if (group == null || !context.mounted) return;
        await apply(
          () => api.updateEnvironment(env.id, groupId: group.id),
          'Moved to ${group.name}.',
        );
      case 'snapshot':
        await apply(
            () => api.snapshotEnvironment(env.id), 'Snapshot refreshed.');
      case 'delete':
        final confirmed = await confirmAction(
          context,
          title: 'Remove environment',
          message:
              'Remove "${env.name}" from Portainer? Containers on it keep running; '
              'Portainer just stops managing them.',
          confirmLabel: 'Remove',
          destructive: true,
        );
        if (!confirmed || !context.mounted) return;
        await apply(
            () => api.deleteEnvironment(env.id), 'Environment removed.');
    }
  }
}
