import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/formatters.dart';
import '../../data/api/docker_api.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';
import 'images_screen.dart';

class ImageDetailScreen extends ConsumerWidget {
  const ImageDetailScreen({super.key, required this.id});

  final String id;

  Future<void> _remove(BuildContext context, WidgetRef ref, ImageDetails image,
      List<String> users) async {
    var force = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Remove image?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(image.repoTags.isEmpty
                  ? shortId(image.id)
                  : image.repoTags.join('\n')),
              if (users.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Used by ${users.join(', ')}.'),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: force,
                onChanged: (value) => setState(() => force = value ?? false),
                title: const Text('Force'),
                subtitle: const Text('Also remove when tagged more than once '
                    'or used by stopped containers'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final env = await requireEnvironmentFor(ref);
    if (!context.mounted) return;
    final done = await runAction(
      context,
      ref,
      () => env.docker.removeImage(image.id, force: force),
      progress: 'Removing image…',
      success: 'Image removed.',
    );
    if (done && context.mounted) context.pop();
  }

  Future<void> _tag(
      BuildContext context, WidgetRef ref, ImageDetails image) async {
    final value = await promptText(
      context,
      title: 'Add tag',
      label: 'repository:tag',
      helperText: 'e.g. myregistry.local/app:backup',
    );
    if (value == null || !context.mounted) return;
    final (repo, tag) = splitImageReference(value);
    final env = await requireEnvironmentFor(ref);
    if (!context.mounted) return;
    await runAction(
      context,
      ref,
      () => env.docker.tagImage(image.id, repo: repo, tag: tag),
      success: 'Tagged $repo:$tag.',
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final image = ref.watch(imageDetailsProvider(id));
    final usage = imageUsage(ref.watch(containersProvider).value ?? const []);
    return Scaffold(
      appBar: AppBar(
        title: Text(image.value?.repoTags.firstOrNull ?? shortId(id)),
        actions: [
          if (image.value != null)
            PopupMenuButton<String>(
              onSelected: (value) {
                final data = image.value!;
                switch (value) {
                  case 'pull':
                    if (data.repoTags.isNotEmpty) {
                      context.push('/images/pull', extra: data.repoTags.first);
                    }
                  case 'tag':
                    _tag(context, ref, data);
                  case 'inspect':
                    context.push('/json', extra: ('Image', data.raw));
                  case 'remove':
                    _remove(context, ref, data, usage[data.id] ?? const []);
                }
              },
              itemBuilder: (context) => [
                if (image.value!.repoTags.isNotEmpty)
                  const PopupMenuItem(value: 'pull', child: Text('Pull again')),
                const PopupMenuItem(value: 'tag', child: Text('Add tag')),
                const PopupMenuItem(
                    value: 'inspect', child: Text('Inspect (JSON)')),
                const PopupMenuItem(value: 'remove', child: Text('Remove')),
              ],
            ),
        ],
      ),
      body: AsyncView<ImageDetails>(
        value: image,
        onRetry: () => ref.invalidate(imageDetailsProvider(id)),
        builder: (context, data) {
          final users = usage[data.id] ?? const [];
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              SectionCard(
                title: 'Image',
                children: [
                  InfoRow(
                      label: 'ID', value: shortId(data.id), monospace: true),
                  InfoRow(
                    label: 'Tags',
                    value: data.repoTags.isEmpty
                        ? '<none>'
                        : data.repoTags.join('\n'),
                  ),
                  InfoRow(label: 'Size', value: formatBytes(data.size)),
                  InfoRow(
                      label: 'Created', value: formatDateTime(data.created)),
                  InfoRow(
                      label: 'Platform',
                      value: '${data.os}/${data.architecture}'),
                  if (data.author.isNotEmpty)
                    InfoRow(label: 'Author', value: data.author),
                ],
              ),
              SectionCard(
                title: 'Used by',
                children: [
                  if (users.isEmpty)
                    const Text('No containers use this image.'),
                  for (final name in users) Text(name),
                ],
              ),
              SectionCard(
                title: 'Defaults',
                children: [
                  if (data.entrypoint.isNotEmpty)
                    InfoRow(
                      label: 'Entrypoint',
                      value: data.entrypoint.join(' '),
                      monospace: true,
                    ),
                  InfoRow(
                      label: 'Command',
                      value: data.cmd.join(' '),
                      monospace: true),
                  if (data.workingDir.isNotEmpty)
                    InfoRow(label: 'Working dir', value: data.workingDir),
                  if (data.exposedPorts.isNotEmpty)
                    InfoRow(
                        label: 'Exposed ports',
                        value: data.exposedPorts.join(', ')),
                  if (data.volumes.isNotEmpty)
                    InfoRow(label: 'Volumes', value: data.volumes.join('\n')),
                  for (final line in data.env)
                    InfoRow(
                      label: line.split('=').first,
                      value: line.contains('=')
                          ? line.substring(line.indexOf('=') + 1)
                          : '',
                      monospace: true,
                    ),
                ],
              ),
              SectionCard(
                title: 'Layers',
                subtitle: '${data.history.length} steps',
                children: [
                  for (final layer in data.history)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 72,
                            child: Text(
                              formatBytes(layer.size),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              layer.createdBy
                                  .replaceFirst('/bin/sh -c #(nop) ', '')
                                  .trim(),
                              style: AppTheme.mono,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
