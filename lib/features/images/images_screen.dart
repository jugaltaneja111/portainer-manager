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
import '../../widgets/state_chip.dart';
import '../environments/environment_picker.dart';

enum ImageFilter { all, used, unused, dangling }

/// Image id → names of the containers using it.
Map<String, List<String>> imageUsage(List<ContainerSummary> containers) {
  final usage = <String, List<String>>{};
  for (final container in containers) {
    usage.putIfAbsent(container.imageId, () => []).add(container.name);
  }
  return usage;
}

class ImagesScreen extends ConsumerStatefulWidget {
  const ImagesScreen({super.key});

  @override
  ConsumerState<ImagesScreen> createState() => _ImagesScreenState();
}

class _ImagesScreenState extends ConsumerState<ImagesScreen> {
  final TextEditingController _search = TextEditingController();
  ImageFilter _filter = ImageFilter.all;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(imagesProvider);
    ref.invalidate(containersProvider);
    try {
      await ref.read(imagesProvider.future);
    } catch (_) {}
  }

  Future<void> _prune() async {
    final all = await showDialog<bool>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Remove unused images'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(false),
            child: const ListTile(
              title: Text('Untagged only'),
              subtitle:
                  Text('Dangling layers left behind by rebuilds and pulls'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(true),
            child: const ListTile(
              title: Text('Every unused image'),
              subtitle: Text('Anything no container uses, tagged or not'),
            ),
          ),
        ],
      ),
    );
    if (all == null || !mounted) return;
    var reclaimed = 0;
    final env = await requireEnvironmentFor(ref);
    if (!mounted) return;
    final ok = await runAction(
      context,
      ref,
      () async => reclaimed = await env.docker.pruneImages(danglingOnly: !all),
      progress: 'Removing images…',
    );
    if (ok && mounted) showMessage(context, 'Freed ${formatBytes(reclaimed)}.');
  }

  @override
  Widget build(BuildContext context) {
    final images = ref.watch(imagesProvider);
    final usage = imageUsage(ref.watch(containersProvider).value ?? const []);

    bool matches(ImageSummary image) {
      final used = usage.containsKey(image.id);
      final filterOk = switch (_filter) {
        ImageFilter.all => true,
        ImageFilter.used => used,
        ImageFilter.unused => !used,
        ImageFilter.dangling => image.isDangling,
      };
      final needle = _search.text.trim().toLowerCase();
      return filterOk &&
          (needle.isEmpty ||
              image.repoTags.any((tag) => tag.toLowerCase().contains(needle)) ||
              shortId(image.id).startsWith(needle));
    }

    return Scaffold(
      appBar: AppBar(
        title: const EnvironmentTitle('Images'),
        actions: [
          IconButton(
            tooltip: 'Remove unused',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: _prune,
          ),
          IconButton(
            tooltip: 'Pull image',
            icon: const Icon(Icons.download),
            onPressed: () => context.push('/images/pull'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                isDense: true,
                prefixIcon: Icon(Icons.search),
                hintText: 'Search tags or ID',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                for (final filter in ImageFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(switch (filter) {
                        ImageFilter.all => 'All',
                        ImageFilter.used => 'In use',
                        ImageFilter.unused => 'Unused',
                        ImageFilter.dangling => 'Untagged',
                      }),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _refresh,
              child: AsyncView<List<ImageSummary>>(
                value: images,
                onRetry: _refresh,
                builder: (context, list) {
                  final visible = list.where(matches).toList()
                    ..sort((a, b) => a.displayName.compareTo(b.displayName));
                  final total = visible.fold<int>(0, (sum, i) => sum + i.size);
                  if (visible.isEmpty) {
                    return ListView(children: const [
                      SizedBox(height: 48),
                      EmptyState(
                          icon: Icons.album_outlined, title: 'No images'),
                    ]);
                  }
                  return ListView.builder(
                    itemCount: visible.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Text(
                            '${visible.length} images · ${formatBytes(total)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                      }
                      final image = visible[index - 1];
                      final users = usage[image.id] ?? const [];
                      return ListTile(
                        title: Text(
                          image.displayName,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          [
                            shortId(image.id),
                            formatBytes(image.size),
                            formatRelative(image.created),
                            if (image.tags.length > 1)
                              '+${image.tags.length - 1} tags',
                          ].join(' · '),
                        ),
                        trailing: StateChip(
                          label: users.isEmpty ? 'unused' : 'in use',
                          tone: users.isEmpty ? StateTone.idle : StateTone.good,
                        ),
                        onTap: () => context.push(
                          '/images/${Uri.encodeComponent(image.id)}',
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
