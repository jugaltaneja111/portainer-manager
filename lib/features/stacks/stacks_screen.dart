import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/async_view.dart';
import '../../widgets/auto_refresh.dart';
import '../../widgets/state_chip.dart';
import '../environments/environment_picker.dart';

StateTone stackTone(PortainerStack stack) => switch (stack.status) {
      1 => StateTone.good,
      3 => StateTone.warn,
      4 => StateTone.bad,
      _ => StateTone.idle,
    };

class StacksScreen extends ConsumerWidget {
  const StacksScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stacks = ref.watch(stacksProvider);
    final external = ref.watch(externalStacksProvider).value ?? const [];
    final containers = ref.watch(containersProvider).value ?? const [];

    Future<void> refresh() async {
      ref.invalidate(stacksProvider);
      ref.invalidate(containersProvider);
      try {
        await ref.read(stacksProvider.future);
      } catch (_) {}
    }

    return Scaffold(
      appBar: AppBar(
        title: const EnvironmentTitle('Stacks'),
        actions: [
          IconButton(
            tooltip: 'New stack',
            icon: const Icon(Icons.add),
            onPressed: () => context.push('/stacks/new'),
          ),
        ],
      ),
      body: AutoRefresh(
        providers: [stacksProvider, containersProvider],
        child: RefreshIndicator(
          onRefresh: refresh,
          child: AsyncView<List<PortainerStack>>(
            value: stacks,
            onRetry: refresh,
            builder: (context, list) {
              if (list.isEmpty && external.isEmpty) {
                return ListView(
                  children: [
                    const SizedBox(height: 48),
                    EmptyState(
                      icon: Icons.layers_outlined,
                      title: 'No stacks',
                      message: 'Deploy a docker-compose file, a Git repository '
                          'or an app template.',
                      action: FilledButton.icon(
                        onPressed: () => context.push('/stacks/new'),
                        icon: const Icon(Icons.add),
                        label: const Text('New stack'),
                      ),
                    ),
                  ],
                );
              }
              final sorted = [...list]
                ..sort((a, b) => a.name.compareTo(b.name));
              return ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  for (final stack in sorted)
                    _StackTile(
                      stack: stack,
                      containers: containers
                          .where((c) => c.composeProject == stack.name)
                          .toList(),
                    ),
                  if (external.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Text(
                        'Created outside Portainer',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        'Compose projects started with docker compose on the '
                        'host. You can manage their containers, but not the '
                        'compose file.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    for (final stack in external)
                      ListTile(
                        leading: const Icon(Icons.layers_outlined),
                        title: Text(stack.name),
                        subtitle: Text(
                          '${stack.running}/${stack.containers.length} running · limited',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => context.push(
                          '/stacks/external/${Uri.encodeComponent(stack.name)}',
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _StackTile extends StatelessWidget {
  const _StackTile({required this.stack, required this.containers});

  final PortainerStack stack;
  final List<ContainerSummary> containers;

  @override
  Widget build(BuildContext context) {
    final running = containers.where((c) => c.isRunning).length;
    final unhealthy = containers.where((c) => c.health == 'unhealthy').length;
    return ListTile(
      leading: Icon(stack.isGit ? Icons.account_tree_outlined : Icons.layers),
      title: Row(
        children: [
          Flexible(child: Text(stack.name, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          StateChip(
              label: stack.statusLabel.toLowerCase(), tone: stackTone(stack)),
        ],
      ),
      subtitle: Text(
        [
          '$running/${containers.length} running',
          if (unhealthy > 0) '$unhealthy unhealthy',
          if (stack.isGit) 'git',
          if (stack.updated != null)
            'updated ${formatRelative(stack.updated)}'
          else if (stack.created != null)
            'created ${formatRelative(stack.created)}',
        ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/stacks/${stack.id}'),
    );
  }
}
