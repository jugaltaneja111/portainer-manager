import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/async_view.dart';
import '../../widgets/auto_refresh.dart';
import '../../widgets/state_chip.dart';
import '../environments/environment_picker.dart';
import 'container_actions.dart';

enum ContainerFilter { all, running, stopped, unhealthy }

extension on ContainerFilter {
  String get label => switch (this) {
        ContainerFilter.all => 'All',
        ContainerFilter.running => 'Running',
        ContainerFilter.stopped => 'Stopped',
        ContainerFilter.unhealthy => 'Problems',
      };

  bool matches(ContainerSummary c) => switch (this) {
        ContainerFilter.all => true,
        ContainerFilter.running => c.isRunning || c.isPaused,
        ContainerFilter.stopped => !c.isRunning && !c.isPaused,
        ContainerFilter.unhealthy => c.health == 'unhealthy' ||
            c.state == 'restarting' ||
            c.state == 'dead' ||
            (c.state == 'exited' && !c.status.startsWith('Exited (0)')),
      };
}

/// Filters and sorts; exposed for tests.
List<ContainerSummary> filterContainers(
  List<ContainerSummary> containers, {
  required ContainerFilter filter,
  required String query,
}) {
  final needle = query.trim().toLowerCase();
  final result = containers.where((c) {
    if (!filter.matches(c)) return false;
    if (needle.isEmpty) return true;
    return c.name.toLowerCase().contains(needle) ||
        c.image.toLowerCase().contains(needle) ||
        (c.composeProject?.toLowerCase().contains(needle) ?? false) ||
        c.id.startsWith(needle);
  }).toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return result;
}

class ContainersScreen extends ConsumerStatefulWidget {
  const ContainersScreen({super.key});

  @override
  ConsumerState<ContainersScreen> createState() => _ContainersScreenState();
}

class _ContainersScreenState extends ConsumerState<ContainersScreen> {
  final TextEditingController _search = TextEditingController();
  ContainerFilter _filter = ContainerFilter.all;
  bool _groupByStack = false;
  final Set<String> _selected = {};

  bool get _selecting => _selected.isNotEmpty;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    ref.invalidate(containersProvider);
    try {
      await ref.read(containersProvider.future);
    } catch (_) {}
  }

  void _toggle(String id) => setState(() {
        if (!_selected.remove(id)) _selected.add(id);
      });

  Future<void> _bulk(
    ContainerAction action,
    List<ContainerSummary> all,
  ) async {
    final targets = all
        .where((c) => _selected.contains(c.id))
        .map((c) =>
            ContainerRef(id: c.id, name: c.name, isPortainer: c.isPortainer))
        .toList();
    final ok = await performContainerAction(context, ref, action, targets);
    if (ok && mounted) setState(_selected.clear);
  }

  @override
  Widget build(BuildContext context) {
    final containers = ref.watch(containersProvider);
    final all = containers.value ?? const <ContainerSummary>[];

    return Scaffold(
      appBar: _selecting
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => setState(_selected.clear),
              ),
              title: Text('${_selected.length} selected'),
              actions: [
                for (final action in const [
                  ContainerAction.start,
                  ContainerAction.stop,
                  ContainerAction.restart,
                ])
                  IconButton(
                    tooltip: action.label,
                    icon: Icon(action.icon),
                    onPressed: () => _bulk(action, all),
                  ),
                PopupMenuButton<ContainerAction>(
                  onSelected: (action) => _bulk(action, all),
                  itemBuilder: (context) => [
                    for (final action in const [
                      ContainerAction.pause,
                      ContainerAction.unpause,
                      ContainerAction.kill,
                      ContainerAction.remove,
                    ])
                      PopupMenuItem(value: action, child: Text(action.label)),
                  ],
                ),
              ],
            )
          : AppBar(
              title: const EnvironmentTitle('Containers'),
              actions: [
                IconButton(
                  tooltip: _groupByStack ? 'Flat list' : 'Group by stack',
                  icon: Icon(_groupByStack
                      ? Icons.view_list_outlined
                      : Icons.account_tree_outlined),
                  onPressed: () =>
                      setState(() => _groupByStack = !_groupByStack),
                ),
                IconButton(
                  tooltip: 'New container',
                  icon: const Icon(Icons.add),
                  onPressed: () => context.push('/containers/new'),
                ),
              ],
            ),
      body: AutoRefresh(
        providers: [containersProvider],
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search name, image or stack',
                  border: const OutlineInputBorder(),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(_search.clear),
                        ),
                ),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (final filter in ContainerFilter.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(
                          '${filter.label} (${all.where(filter.matches).length})',
                        ),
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
                child: AsyncView<List<ContainerSummary>>(
                  value: containers,
                  onRetry: _refresh,
                  builder: (context, list) {
                    final visible = filterContainers(
                      list,
                      filter: _filter,
                      query: _search.text,
                    );
                    if (visible.isEmpty) {
                      return ListView(
                        children: const [
                          SizedBox(height: 48),
                          EmptyState(
                            icon: Icons.view_in_ar_outlined,
                            title: 'No containers match',
                          ),
                        ],
                      );
                    }
                    return _groupByStack
                        ? _grouped(visible)
                        : ListView.builder(
                            itemCount: visible.length,
                            itemBuilder: (context, index) =>
                                _row(visible[index]),
                          );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _grouped(List<ContainerSummary> visible) {
    final groups = <String, List<ContainerSummary>>{};
    for (final container in visible) {
      groups
          .putIfAbsent(container.composeProject ?? '', () => [])
          .add(container);
    }
    final keys = groups.keys.toList()
      ..sort((a, b) {
        if (a.isEmpty) return 1;
        if (b.isEmpty) return -1;
        return a.compareTo(b);
      });
    return ListView(
      children: [
        for (final key in keys) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              key.isEmpty ? 'Not in a stack' : key,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          for (final container in groups[key]!) _row(container),
        ],
      ],
    );
  }

  Widget _row(ContainerSummary c) {
    final theme = Theme.of(context);
    final health = c.health;
    final selected = _selected.contains(c.id);
    final ports = c.publishedPorts;
    return ListTile(
      selected: selected,
      leading: _selecting
          ? Checkbox(value: selected, onChanged: (_) => _toggle(c.id))
          : Padding(
              padding: const EdgeInsets.only(top: 6),
              child: StateDot(tone: stateTone(c.state, health: health)),
            ),
      minLeadingWidth: 12,
      title: Row(
        children: [
          Flexible(child: Text(c.name, overflow: TextOverflow.ellipsis)),
          if (health != null) ...[
            const SizedBox(width: 6),
            StateChip(
              label: health,
              tone: health == 'healthy'
                  ? StateTone.good
                  : (health == 'starting' ? StateTone.warn : StateTone.bad),
            ),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(c.image, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(
            [
              c.status,
              if (c.composeProject != null && !_groupByStack)
                'stack ${c.composeProject}',
              if (ports.isNotEmpty)
                ports.take(3).map((p) => p.label).join(', ') +
                    (ports.length > 3 ? ' …' : ''),
            ].join(' · '),
            style: theme.textTheme.bodySmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      isThreeLine: true,
      trailing: _selecting
          ? null
          : IconButton(
              icon: const Icon(Icons.more_vert),
              onPressed: () => _quickActions(c),
            ),
      onTap: _selecting
          ? () => _toggle(c.id)
          : () => context.push('/containers/${c.id}'),
      onLongPress: () => _toggle(c.id),
    );
  }

  Future<void> _quickActions(ContainerSummary c) async {
    final target =
        ContainerRef(id: c.id, name: c.name, isPortainer: c.isPortainer);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title:
                  Text(c.name, style: Theme.of(context).textTheme.titleMedium),
              subtitle: Text(c.image),
            ),
            for (final action in ContainerAction.forState(c.state))
              ListTile(
                leading: Icon(action.icon),
                title: Text(action.label),
                onTap: () => Navigator.of(context).pop(action.name),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.article_outlined),
              title: const Text('Logs'),
              onTap: () => Navigator.of(context).pop('logs'),
            ),
            if (c.isRunning) ...[
              ListTile(
                leading: const Icon(Icons.monitor_heart_outlined),
                title: const Text('Stats'),
                onTap: () => Navigator.of(context).pop('stats'),
              ),
              ListTile(
                leading: const Icon(Icons.terminal),
                title: const Text('Console'),
                onTap: () => Navigator.of(context).pop('console'),
              ),
            ],
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case 'logs' || 'stats' || 'console':
        context.push('/containers/${c.id}/$choice');
      default:
        final action =
            ContainerAction.values.firstWhere((a) => a.name == choice);
        await performContainerAction(context, ref, action, [target]);
    }
  }
}
