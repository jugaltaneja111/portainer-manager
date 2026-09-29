import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/auto_refresh.dart';
import '../../widgets/form_fields.dart';
import '../../widgets/state_chip.dart';
import 'container_actions.dart';
import 'image_updates.dart';

class ContainerDetailScreen extends ConsumerWidget {
  const ContainerDetailScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final details = ref.watch(containerDetailsProvider(id));
    final title = details.value?.name ?? shortId(id);

    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            if (details.value != null) _MoreMenu(details: details.value!),
          ],
          bottom: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(text: 'Overview'),
              Tab(text: 'Config'),
              Tab(text: 'Network'),
              Tab(text: 'Storage'),
              Tab(text: 'Processes'),
            ],
          ),
        ),
        body: AutoRefresh(
          providers: [containerDetailsProvider(id)],
          child: AsyncView<ContainerDetails>(
            value: details,
            onRetry: () => ref.invalidate(containerDetailsProvider(id)),
            builder: (context, c) => TabBarView(
              children: [
                _Overview(c: c),
                _Config(c: c),
                _Network(c: c),
                _Storage(c: c),
                _Processes(c: c),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

ContainerRef _refOf(ContainerDetails c) =>
    ContainerRef(id: c.id, name: c.name, isPortainer: c.isPortainer);

class _MoreMenu extends ConsumerWidget {
  const _MoreMenu({required this.details});

  final ContainerDetails details;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      onSelected: (value) async {
        final target = _refOf(details);
        switch (value) {
          case 'rename':
            await renameContainer(context, ref, target);
          case 'recreate':
            final newId = await recreateContainer(context, ref, target);
            if (newId != null && newId != details.id && context.mounted) {
              context.pushReplacement('/containers/$newId');
            }
          case 'duplicate':
            context.push('/containers/new', extra: details);
          case 'inspect':
            context.push('/containers/${details.id}/inspect');
          case 'copy-id':
            await Clipboard.setData(ClipboardData(text: details.id));
            if (context.mounted) showMessage(context, 'Container ID copied.');
          case 'remove':
            final ok = await performContainerAction(
                context, ref, ContainerAction.remove, [target]);
            if (ok && context.mounted) context.pop();
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem(
            value: 'recreate', child: Text('Recreate / update image')),
        PopupMenuItem(value: 'duplicate', child: Text('Duplicate / edit')),
        PopupMenuItem(value: 'rename', child: Text('Rename')),
        PopupMenuItem(value: 'inspect', child: Text('Inspect (JSON)')),
        PopupMenuItem(value: 'copy-id', child: Text('Copy ID')),
        PopupMenuItem(value: 'remove', child: Text('Remove')),
      ],
    );
  }
}

class _Overview extends ConsumerWidget {
  const _Overview({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final health = c.health;
    final actions = ContainerAction.forState(c.state)
        .where((action) => action != ContainerAction.remove)
        .toList();
    final started = c.startedAt;

    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(containerDetailsProvider(c.id)),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (c.isPortainer)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(
                message: 'This container runs Portainer. Stopping or removing '
                    'it disconnects this app.',
              ),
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
                        label: c.state,
                        tone: stateTone(c.state, health: health),
                      ),
                      if (health != null) ...[
                        const SizedBox(width: 8),
                        StateChip(
                          label: health,
                          tone: health == 'healthy'
                              ? StateTone.good
                              : (health == 'starting'
                                  ? StateTone.warn
                                  : StateTone.bad),
                        ),
                      ],
                      const Spacer(),
                      if (c.running && started != null)
                        Text(
                          'up ${formatDurationShort(DateTime.now().difference(started))}',
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final action in actions)
                        FilledButton.tonalIcon(
                          onPressed: () => performContainerAction(
                              context, ref, action, [_refOf(c)]),
                          icon: Icon(action.icon, size: 18),
                          label: Text(action.label),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () =>
                            context.push('/containers/${c.id}/logs'),
                        icon: const Icon(Icons.article_outlined, size: 18),
                        label: const Text('Logs'),
                      ),
                      OutlinedButton.icon(
                        onPressed: c.running
                            ? () => context.push('/containers/${c.id}/stats')
                            : null,
                        icon:
                            const Icon(Icons.monitor_heart_outlined, size: 18),
                        label: const Text('Stats'),
                      ),
                      OutlinedButton.icon(
                        onPressed: c.running
                            ? () => context.push('/containers/${c.id}/console')
                            : null,
                        icon: const Icon(Icons.terminal, size: 18),
                        label: const Text('Console'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          _ImageUpdateCard(c: c),
          SectionCard(
            title: 'Container',
            children: [
              InfoRow(label: 'ID', value: shortId(c.id), monospace: true),
              InfoRow(label: 'Image', value: c.image),
              InfoRow(
                  label: 'Image ID',
                  value: shortId(c.imageId),
                  monospace: true),
              InfoRow(label: 'Created', value: formatDateTime(c.created)),
              if (started != null)
                InfoRow(label: 'Started', value: formatDateTime(started)),
              if (!c.running && c.finishedAt != null)
                InfoRow(
                  label: 'Finished',
                  value: '${formatDateTime(c.finishedAt)} (exit ${c.exitCode})',
                ),
              if (c.oomKilled)
                InfoRow(
                  label: 'OOM',
                  value: 'Killed for running out of memory',
                  valueColor: theme.colorScheme.error,
                ),
              if (c.error != null)
                InfoRow(
                  label: 'Error',
                  value: c.error!,
                  valueColor: theme.colorScheme.error,
                ),
              InfoRow(label: 'Restart policy', value: c.restartPolicy),
              InfoRow(label: 'Restarts', value: '${c.restartCount}'),
              if (c.composeProject != null)
                InfoRow(label: 'Stack', value: c.composeProject!),
              if (c.memoryLimit > 0)
                InfoRow(
                    label: 'Memory limit', value: formatBytes(c.memoryLimit)),
              if (c.nanoCpus > 0)
                InfoRow(
                  label: 'CPU limit',
                  value: (c.nanoCpus / 1e9).toStringAsFixed(2),
                ),
              if (c.privileged)
                const InfoRow(label: 'Privileged', value: 'yes'),
            ],
          ),
          if (c.healthLog.isNotEmpty)
            SectionCard(
              title: 'Health checks',
              subtitle: 'Most recent last',
              children: [
                for (final log in c.healthLog.reversed.take(5))
                  InfoRow(
                    label: '${formatClock(log.start)} · exit ${log.exitCode}',
                    value: log.output.isEmpty ? '(no output)' : log.output,
                    valueColor:
                        log.exitCode == 0 ? null : theme.colorScheme.error,
                    monospace: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Whether a newer image is out, with an Update button when it is.
class _ImageUpdateCard extends ConsumerWidget {
  const _ImageUpdateCard({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(settingsProvider.select((s) => s.imageUpdateChecks))) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final update = ref.watch(imageUpdatesProvider)[c.id];
    final checking = ref.watch(
      imageUpdateCheckerProvider.select((cache) => cache.checking),
    );
    final (IconData icon, StateTone tone, String text) =
        switch (update?.state) {
      ImageUpdateState.available => (
          Icons.system_update_alt,
          StateTone.warn,
          'A newer ${c.image} is available.',
        ),
      ImageUpdateState.upToDate => (
          Icons.check_circle_outline,
          StateTone.good,
          'Image is up to date.',
        ),
      ImageUpdateState.pinned => (
          Icons.push_pin_outlined,
          StateTone.idle,
          'Image is pinned by digest, so it never changes.',
        ),
      ImageUpdateState.unknown => (
          Icons.help_outline,
          StateTone.idle,
          'Can\'t check for updates. ${update?.reason ?? ''}'.trim(),
        ),
      null => (
          Icons.update,
          StateTone.idle,
          checking ? 'Checking for a newer image…' : 'Not checked yet.',
        ),
    };
    final scheme = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: update?.isAvailable ?? false ? tone.background(scheme) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Icon(
              icon,
              size: 20,
              color: tone == StateTone.idle
                  ? scheme.onSurfaceVariant
                  : tone.foreground(scheme),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: update?.isAvailable ?? false
                      ? tone.foreground(scheme)
                      : null,
                ),
              ),
            ),
            if (update?.isAvailable ?? false)
              FilledButton.icon(
                onPressed: () async {
                  final newId = await updateContainerImage(
                    context,
                    ref,
                    id: c.id,
                    name: c.name,
                    image: c.image,
                    isPortainer: c.isPortainer,
                    stack: c.composeProject,
                  );
                  if (newId != null && newId != c.id && context.mounted) {
                    context.pushReplacement('/containers/$newId');
                  }
                },
                icon: const Icon(Icons.system_update_alt, size: 18),
                label: const Text('Update'),
              )
            else if (!checking)
              IconButton(
                tooltip: 'Check again',
                icon: const Icon(Icons.refresh),
                onPressed: () => recheckImageUpdates(ref),
              ),
          ],
        ),
      ),
    );
  }
}

class _Config extends StatelessWidget {
  const _Config({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context) {
    final labels = c.labels.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        SectionCard(
          title: 'Command',
          children: [
            InfoRow(
              label: 'Entrypoint',
              value: c.entrypoint.isEmpty
                  ? '(image default)'
                  : c.entrypoint.join(' '),
              monospace: true,
            ),
            InfoRow(
              label: 'Command',
              value: c.cmd.isEmpty ? '(image default)' : c.cmd.join(' '),
              monospace: true,
            ),
            InfoRow(
              label: 'Working dir',
              value: c.workingDir.isEmpty ? '/' : c.workingDir,
              monospace: true,
            ),
            InfoRow(
                label: 'User',
                value: c.user.isEmpty ? 'root (default)' : c.user),
            InfoRow(label: 'Hostname', value: c.hostname),
            InfoRow(label: 'TTY', value: c.tty ? 'yes' : 'no'),
          ],
        ),
        SectionCard(
          title: 'Environment',
          subtitle: '${c.env.length} variables',
          children: [
            for (final line in c.env) _EnvLine(line: line),
          ],
        ),
        if (labels.isNotEmpty)
          SectionCard(
            title: 'Labels',
            children: [
              for (final entry in labels)
                InfoRow(label: entry.key, value: entry.value, monospace: true),
            ],
          ),
      ],
    );
  }
}

/// Values of variables that look like secrets are hidden until tapped.
class _EnvLine extends StatefulWidget {
  const _EnvLine({required this.line});

  final String line;

  @override
  State<_EnvLine> createState() => _EnvLineState();
}

class _EnvLineState extends State<_EnvLine> {
  static final RegExp _secret =
      RegExp(r'pass|secret|token|key|credential', caseSensitive: false);

  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final index = widget.line.indexOf('=');
    final name = index < 0 ? widget.line : widget.line.substring(0, index);
    final value = index < 0 ? '' : widget.line.substring(index + 1);
    final hidden = _secret.hasMatch(name) && !_revealed && value.isNotEmpty;
    return InkWell(
      onTap: hidden ? () => setState(() => _revealed = true) : null,
      child: InfoRow(
        label: name,
        value: hidden ? '•••••• (tap to show)' : value,
        monospace: true,
      ),
    );
  }
}

class _Network extends StatelessWidget {
  const _Network({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context) {
    final bindings = c.portBindings;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        SectionCard(
          title: 'Ports',
          children: [
            if (bindings.isEmpty) const Text('No exposed ports.'),
            for (final entry in bindings.entries)
              InfoRow(
                label: entry.key,
                value: entry.value.isEmpty
                    ? 'not published'
                    : entry.value.join(', '),
                monospace: true,
              ),
          ],
        ),
        SectionCard(
          title: 'Networks',
          subtitle: 'Mode: ${c.networkMode}',
          children: [
            if (c.networks.isEmpty) const Text('Not attached to a network.'),
            for (final net in c.networks) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(net.name),
                subtitle: Text(
                  [
                    if (net.ipAddress.isNotEmpty) 'IP ${net.ipAddress}',
                    if (net.gateway.isNotEmpty) 'gateway ${net.gateway}',
                    if (net.macAddress.isNotEmpty) 'MAC ${net.macAddress}',
                    if (net.aliases.isNotEmpty)
                      'aliases ${net.aliases.join(', ')}',
                  ].join('\n'),
                ),
                onTap: net.networkId.isEmpty
                    ? null
                    : () => context.push('/networks/${net.networkId}'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _Storage extends StatelessWidget {
  const _Storage({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        SectionCard(
          title: 'Mounts',
          children: [
            if (c.mounts.isEmpty) const Text('No volumes or bind mounts.'),
            for (final mount in c.mounts)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  mount.type == 'volume'
                      ? Icons.storage
                      : Icons.folder_outlined,
                ),
                title: Text(mount.destination),
                subtitle: Text(
                  '${mount.type}: ${mount.name ?? mount.source}'
                  '${mount.readWrite ? '' : ' (read-only)'}',
                ),
                onTap: mount.type == 'volume' && mount.name != null
                    ? () => context.push('/volumes/${mount.name}')
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}

class _Processes extends ConsumerWidget {
  const _Processes({required this.c});

  final ContainerDetails c;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!c.running) {
      return const EmptyState(
        icon: Icons.memory,
        title: 'Not running',
        message: 'Start the container to see its processes.',
      );
    }
    final top = ref.watch(containerTopProvider(c.id));
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(containerTopProvider(c.id)),
      child: AsyncView(
        value: top,
        onRetry: () => ref.invalidate(containerTopProvider(c.id)),
        builder: (context, data) {
          final (titles, rows) = data;
          return ListView(
            children: [
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columnSpacing: 16,
                  columns: [
                    for (final title in titles) DataColumn(label: Text(title)),
                  ],
                  rows: [
                    for (final row in rows)
                      DataRow(cells: [
                        for (var i = 0; i < titles.length; i++)
                          DataCell(Text(
                            i < row.length ? row[i] : '',
                            style: const TextStyle(fontFamily: 'monospace'),
                          )),
                      ]),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
