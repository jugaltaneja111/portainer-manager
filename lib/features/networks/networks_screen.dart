import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';
import '../environments/environment_picker.dart';

class NetworksScreen extends ConsumerWidget {
  const NetworksScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final networks = ref.watch(networksProvider);
    final containers = ref.watch(containersProvider).value ?? const [];
    int attached(NetworkSummary n) =>
        containers.where((c) => c.networks.contains(n.name)).length;

    return Scaffold(
      appBar: AppBar(
        title: const EnvironmentTitle('Networks'),
        actions: [
          IconButton(
            tooltip: 'Remove unused',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: () async {
              final ok = await confirmAction(
                context,
                title: 'Remove unused networks?',
                message: 'Every custom network without containers is removed.',
                confirmLabel: 'Remove',
              );
              if (!ok || !context.mounted) return;
              final env = await requireEnvironmentFor(ref);
              if (!context.mounted) return;
              await runAction(
                context,
                ref,
                () => env.docker.pruneNetworks(),
                success: 'Unused networks removed.',
              );
            },
          ),
          IconButton(
            tooltip: 'New network',
            icon: const Icon(Icons.add),
            onPressed: () async {
              final created = await showDialog<bool>(
                context: context,
                builder: (context) => const _CreateNetworkDialog(),
              );
              if (created == true) refreshEnvironmentData(ref);
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(networksProvider);
          ref.invalidate(containersProvider);
        },
        child: AsyncView<List<NetworkSummary>>(
          value: networks,
          onRetry: () => ref.invalidate(networksProvider),
          builder: (context, list) {
            final sorted = [...list]..sort((a, b) {
                if (a.isPredefined != b.isPredefined) {
                  return a.isPredefined ? 1 : -1;
                }
                return a.name.compareTo(b.name);
              });
            return ListView.builder(
              itemCount: sorted.length,
              itemBuilder: (context, index) {
                final network = sorted[index];
                final count = attached(network);
                return ListTile(
                  leading: Icon(
                    network.isPredefined ? Icons.lan : Icons.lan_outlined,
                  ),
                  title: Text(network.name),
                  subtitle: Text([
                    network.driver,
                    if (network.subnets.isNotEmpty) network.subnets.join(', '),
                    if (network.internal) 'internal',
                    '$count containers',
                  ].join(' · ')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/networks/${network.id}'),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _CreateNetworkDialog extends ConsumerStatefulWidget {
  const _CreateNetworkDialog();

  @override
  ConsumerState<_CreateNetworkDialog> createState() =>
      _CreateNetworkDialogState();
}

class _CreateNetworkDialogState extends ConsumerState<_CreateNetworkDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _subnet = TextEditingController();
  final TextEditingController _gateway = TextEditingController();
  String _driver = 'bridge';
  bool _internal = false;
  bool _attachable = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _subnet.dispose();
    _gateway.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (!RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*$').hasMatch(name)) {
      setState(() => _error = 'Letters, digits, _ . and -');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final env = await requireEnvironmentFor(ref);
      await env.docker.createNetwork(
        name: name,
        driver: _driver,
        subnet: _subnet.text.trim(),
        gateway: _gateway.text.trim(),
        internal: _internal,
        attachable: _attachable,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New network'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error != null) InlineError(message: _error!),
            LabeledTextField(label: 'Name', controller: _name),
            LabeledDropdown<String>(
              label: 'Driver',
              value: _driver,
              items: const [
                DropdownMenuItem(value: 'bridge', child: Text('bridge')),
                DropdownMenuItem(value: 'macvlan', child: Text('macvlan')),
                DropdownMenuItem(value: 'ipvlan', child: Text('ipvlan')),
              ],
              onChanged: (value) => setState(() => _driver = value ?? 'bridge'),
            ),
            LabeledTextField(
              label: 'Subnet (optional)',
              controller: _subnet,
              helperText: 'e.g. 172.30.0.0/16',
            ),
            LabeledTextField(label: 'Gateway (optional)', controller: _gateway),
            LabeledSwitch(
              title: 'Internal',
              subtitle: 'No outbound internet access',
              value: _internal,
              onChanged: (value) => setState(() => _internal = value),
            ),
            LabeledSwitch(
              title: 'Attachable',
              value: _attachable,
              onChanged: (value) => setState(() => _attachable = value),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class NetworkDetailScreen extends ConsumerWidget {
  const NetworkDetailScreen({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final network = ref.watch(networkDetailsProvider(id));
    return Scaffold(
      appBar: AppBar(
        title: Text(network.value?.name ?? 'Network'),
        actions: [
          if (network.value != null && !network.value!.isPredefined)
            IconButton(
              tooltip: 'Remove',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                final ok = await confirmAction(
                  context,
                  title: 'Remove ${network.value!.name}?',
                  message: 'Containers must be disconnected first.',
                  confirmLabel: 'Remove',
                  destructive: true,
                );
                if (!ok || !context.mounted) return;
                final env = await requireEnvironmentFor(ref);
                if (!context.mounted) return;
                final done = await runAction(
                  context,
                  ref,
                  () => env.docker.removeNetwork(id),
                  success: 'Network removed.',
                );
                if (done && context.mounted) context.pop();
              },
            ),
        ],
      ),
      floatingActionButton: network.value == null ||
              network.value!.name == 'host' ||
              network.value!.name == 'none'
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _connect(context, ref, network.value!),
              icon: const Icon(Icons.link),
              label: const Text('Connect container'),
            ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(networkDetailsProvider(id)),
        child: AsyncView<NetworkSummary>(
          value: network,
          onRetry: () => ref.invalidate(networkDetailsProvider(id)),
          builder: (context, n) => ListView(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 88),
            children: [
              SectionCard(
                title: 'Network',
                children: [
                  InfoRow(label: 'ID', value: shortId(n.id), monospace: true),
                  InfoRow(label: 'Driver', value: n.driver),
                  InfoRow(label: 'Scope', value: n.scope),
                  if (n.subnets.isNotEmpty)
                    InfoRow(label: 'Subnet', value: n.subnets.join(', ')),
                  if (n.gateways.isNotEmpty)
                    InfoRow(label: 'Gateway', value: n.gateways.join(', ')),
                  InfoRow(label: 'Internal', value: n.internal ? 'yes' : 'no'),
                  InfoRow(
                      label: 'Attachable', value: n.attachable ? 'yes' : 'no'),
                  if (n.created != null)
                    InfoRow(label: 'Created', value: formatDateTime(n.created)),
                ],
              ),
              SectionCard(
                title: 'Containers',
                children: [
                  if (n.containers.isEmpty) const Text('None attached.'),
                  for (final endpoint in n.containers)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(endpoint.name),
                      subtitle: Text(endpoint.ipv4),
                      onTap: () =>
                          context.push('/containers/${endpoint.containerId}'),
                      trailing: IconButton(
                        tooltip: 'Disconnect',
                        icon: const Icon(Icons.link_off),
                        onPressed: () async {
                          final ok = await confirmAction(
                            context,
                            title: 'Disconnect ${endpoint.name}?',
                            message: 'It loses its address on ${n.name}.',
                            confirmLabel: 'Disconnect',
                          );
                          if (!ok || !context.mounted) return;
                          final env = await requireEnvironmentFor(ref);
                          if (!context.mounted) return;
                          await runAction(
                            context,
                            ref,
                            () => env.docker
                                .disconnectNetwork(n.id, endpoint.containerId),
                            success: 'Disconnected.',
                          );
                        },
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _connect(
    BuildContext context,
    WidgetRef ref,
    NetworkSummary network,
  ) async {
    final containers = await ref.read(containersProvider.future);
    if (!context.mounted) return;
    final attached = network.containers.map((e) => e.containerId).toSet();
    final candidates = containers
        .where((c) => !attached.contains(c.id))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final picked = await showDialog<ContainerSummary>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Connect to ${network.name}'),
        children: [
          if (candidates.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Every container is already connected.'),
            ),
          for (final c in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(c),
              child: Text(c.name),
            ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    final env = await requireEnvironmentFor(ref);
    if (!context.mounted) return;
    await runAction(
      context,
      ref,
      () => env.docker.connectNetwork(network.id, picked.id),
      success: '${picked.name} connected.',
    );
  }
}
