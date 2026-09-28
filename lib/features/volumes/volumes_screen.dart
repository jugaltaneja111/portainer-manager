import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';
import '../../widgets/state_chip.dart';
import '../environments/environment_picker.dart';

/// Volume name → names of containers mounting it.
Map<String, List<String>> volumeUsage(List<ContainerSummary> containers) {
  final usage = <String, List<String>>{};
  for (final container in containers) {
    for (final name in container.mountNames) {
      usage.putIfAbsent(name, () => []).add(container.name);
    }
  }
  return usage;
}

class VolumesScreen extends ConsumerStatefulWidget {
  const VolumesScreen({super.key});

  @override
  ConsumerState<VolumesScreen> createState() => _VolumesScreenState();
}

class _VolumesScreenState extends ConsumerState<VolumesScreen> {
  final TextEditingController _search = TextEditingController();
  bool _unusedOnly = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (context) => const _CreateVolumeDialog(),
    );
    if (result == null || !mounted) return;
    final env = await requireEnvironmentFor(ref);
    if (!mounted) return;
    await runAction(
      context,
      ref,
      () => env.docker.createVolume(name: result.$1, driver: result.$2),
      success: 'Volume ${result.$1} created.',
    );
  }

  Future<void> _prune() async {
    final all = await showDialog<bool>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Remove unused volumes'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(false),
            child: const ListTile(
              title: Text('Anonymous volumes only'),
              subtitle: Text('Volumes Docker created without a name'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(true),
            child: ListTile(
              title: const Text('All unused volumes'),
              subtitle: Text(
                'Deletes the data in every volume no container uses',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ),
        ],
      ),
    );
    if (all == null || !mounted) return;
    if (all) {
      final ok = await confirmAction(
        context,
        title: 'Delete all unused volumes?',
        message: 'Their data is gone for good. Stopped stacks lose their data '
            'too, because their containers do not exist while stopped.',
        confirmLabel: 'Delete',
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    final env = await requireEnvironmentFor(ref);
    if (!mounted) return;
    var reclaimed = 0;
    final ok = await runAction(
      context,
      ref,
      () async => reclaimed = await env.docker.pruneVolumes(all: all),
      progress: 'Removing volumes…',
    );
    if (ok && mounted) showMessage(context, 'Freed ${formatBytes(reclaimed)}.');
  }

  @override
  Widget build(BuildContext context) {
    final volumes = ref.watch(volumesProvider);
    final usage = volumeUsage(ref.watch(containersProvider).value ?? const []);

    return Scaffold(
      appBar: AppBar(
        title: const EnvironmentTitle('Volumes'),
        actions: [
          IconButton(
            tooltip: 'Remove unused',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: _prune,
          ),
          IconButton(
            tooltip: 'New volume',
            icon: const Icon(Icons.add),
            onPressed: _create,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search),
                hintText: 'Search volumes',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          SwitchListTile(
            dense: true,
            title: const Text('Unused only'),
            value: _unusedOnly,
            onChanged: (value) => setState(() => _unusedOnly = value),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(volumesProvider);
                ref.invalidate(containersProvider);
              },
              child: AsyncView<List<VolumeSummary>>(
                value: volumes,
                onRetry: () => ref.invalidate(volumesProvider),
                builder: (context, list) {
                  final needle = _search.text.trim().toLowerCase();
                  final visible = list
                      .where((v) => !_unusedOnly || !usage.containsKey(v.name))
                      .where((v) =>
                          needle.isEmpty ||
                          v.name.toLowerCase().contains(needle))
                      .toList()
                    ..sort((a, b) {
                      if (a.isAnonymous != b.isAnonymous) {
                        return a.isAnonymous ? 1 : -1;
                      }
                      return a.name.compareTo(b.name);
                    });
                  if (visible.isEmpty) {
                    return ListView(children: const [
                      SizedBox(height: 48),
                      EmptyState(icon: Icons.storage, title: 'No volumes'),
                    ]);
                  }
                  return ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final volume = visible[index];
                      final users = usage[volume.name] ?? const [];
                      return ListTile(
                        leading: const Icon(Icons.storage),
                        title: Text(
                          volume.isAnonymous
                              ? shortId(volume.name)
                              : volume.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text([
                          volume.driver,
                          if (volume.isAnonymous) 'anonymous',
                          if (volume.composeProject != null)
                            'stack ${volume.composeProject}',
                          if (users.isNotEmpty) users.join(', '),
                        ].join(' · ')),
                        trailing: StateChip(
                          label: users.isEmpty ? 'unused' : 'in use',
                          tone: users.isEmpty ? StateTone.idle : StateTone.good,
                        ),
                        onTap: () => context.push(
                          '/volumes/${Uri.encodeComponent(volume.name)}',
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CreateVolumeDialog extends StatefulWidget {
  const _CreateVolumeDialog();

  @override
  State<_CreateVolumeDialog> createState() => _CreateVolumeDialogState();
}

class _CreateVolumeDialogState extends State<_CreateVolumeDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _driver = TextEditingController(text: 'local');
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _driver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New volume'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LabeledTextField(label: 'Name', controller: _name, errorText: _error),
          LabeledTextField(label: 'Driver', controller: _driver),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final name = _name.text.trim();
            if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]+$').hasMatch(name)) {
              setState(() => _error = 'Letters, digits, _ . - (2+ characters)');
              return;
            }
            Navigator.of(context).pop((name, _driver.text.trim()));
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class VolumeDetailScreen extends ConsumerWidget {
  const VolumeDetailScreen({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volumes = ref.watch(volumesProvider);
    final usage = volumeUsage(ref.watch(containersProvider).value ?? const []);
    final users = usage[name] ?? const [];
    return Scaffold(
      appBar: AppBar(
        title: Text(name.length > 24 ? shortId(name) : name),
        actions: [
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final ok = await confirmAction(
                context,
                title: 'Remove volume?',
                message: users.isEmpty
                    ? 'The data in "$name" is deleted for good.'
                    : 'It is used by ${users.join(', ')}; Docker refuses to '
                        'remove a volume that a container uses.',
                confirmLabel: 'Remove',
                destructive: true,
              );
              if (!ok || !context.mounted) return;
              final env = await requireEnvironmentFor(ref);
              if (!context.mounted) return;
              final done = await runAction(
                context,
                ref,
                () => env.docker.removeVolume(name),
                success: 'Volume removed.',
              );
              if (done && context.mounted) context.pop();
            },
          ),
        ],
      ),
      body: AsyncView<List<VolumeSummary>>(
        value: volumes,
        onRetry: () => ref.invalidate(volumesProvider),
        builder: (context, list) {
          final volume = list.where((v) => v.name == name).firstOrNull;
          if (volume == null) {
            return const EmptyState(
              icon: Icons.storage,
              title: 'Volume not found',
              message: 'It may have been removed.',
            );
          }
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              SectionCard(
                title: 'Volume',
                children: [
                  InfoRow(label: 'Name', value: volume.name, monospace: true),
                  InfoRow(label: 'Driver', value: volume.driver),
                  InfoRow(label: 'Scope', value: volume.scope),
                  InfoRow(
                      label: 'Mount point',
                      value: volume.mountpoint,
                      monospace: true),
                  if (volume.created != null)
                    InfoRow(
                        label: 'Created',
                        value: formatDateTime(volume.created)),
                  for (final entry in volume.options.entries)
                    InfoRow(label: 'Option ${entry.key}', value: entry.value),
                ],
              ),
              SectionCard(
                title: 'Used by',
                children: [
                  if (users.isEmpty)
                    const Text('No containers use this volume.'),
                  for (final user in users) Text(user),
                ],
              ),
              if (volume.labels.isNotEmpty)
                SectionCard(
                  title: 'Labels',
                  children: [
                    for (final entry in volume.labels.entries)
                      InfoRow(
                          label: entry.key,
                          value: entry.value,
                          monospace: true),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }
}
