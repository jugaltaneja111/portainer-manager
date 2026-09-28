import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../data/models/models.dart';
import '../../widgets/actions.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';

class RegistriesScreen extends ConsumerWidget {
  const RegistriesScreen({super.key});

  Future<void> _edit(BuildContext context, WidgetRef ref,
      [Registry? registry]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => _RegistryDialog(registry: registry),
    );
    if (saved == true) ref.invalidate(registriesProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registries = ref.watch(registriesProvider);
    final isAdmin = ref.watch(isAdminProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Registries'),
        actions: [
          if (isAdmin)
            IconButton(
              tooltip: 'Add registry',
              icon: const Icon(Icons.add),
              onPressed: () => _edit(context, ref),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(registriesProvider),
        child: AsyncView<List<Registry>>(
          value: registries,
          onRetry: () => ref.invalidate(registriesProvider),
          isEmpty: (list) => list.isEmpty,
          empty: ListView(children: const [
            SizedBox(height: 48),
            EmptyState(
              icon: Icons.inventory_2_outlined,
              title: 'No registries',
              message: 'Docker Hub works anonymously. Add a registry to pull '
                  'private images with saved credentials.',
            ),
          ]),
          builder: (context, list) => ListView(
            children: [
              for (final registry in list)
                ListTile(
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(registry.name),
                  subtitle: Text([
                    registry.typeLabel,
                    registry.url,
                    if (registry.authentication) 'as ${registry.username}',
                  ].join(' · ')),
                  onTap: isAdmin ? () => _edit(context, ref, registry) : null,
                  trailing: isAdmin
                      ? IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            final ok = await confirmAction(
                              context,
                              title: 'Remove ${registry.name}?',
                              message: 'Portainer forgets these credentials.',
                              confirmLabel: 'Remove',
                              destructive: true,
                            );
                            if (!ok || !context.mounted) return;
                            final api = (await ref
                                    .read(activeConnectionProvider.future))!
                                .api;
                            if (!context.mounted) return;
                            await runAction(
                              context,
                              ref,
                              () => api.deleteRegistry(registry.id),
                              success: 'Registry removed.',
                              refresh: false,
                            );
                            ref.invalidate(registriesProvider);
                          },
                        )
                      : null,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RegistryDialog extends ConsumerStatefulWidget {
  const _RegistryDialog({this.registry});

  final Registry? registry;

  @override
  ConsumerState<_RegistryDialog> createState() => _RegistryDialogState();
}

class _RegistryDialogState extends ConsumerState<_RegistryDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _username;
  final TextEditingController _password = TextEditingController();
  late int _type;
  bool _busy = false;
  String? _error;

  static const Map<int, String> _types = {
    3: 'Custom registry',
    6: 'Docker Hub',
    8: 'GitHub (ghcr.io)',
    4: 'GitLab',
    1: 'Quay.io',
  };

  @override
  void initState() {
    super.initState();
    final registry = widget.registry;
    _name = TextEditingController(text: registry?.name ?? '');
    _url = TextEditingController(text: registry?.url ?? '');
    _username = TextEditingController(text: registry?.username ?? '');
    _type = registry?.type ?? 3;
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final url = _type == 6
        ? 'docker.io'
        : _type == 8
            ? 'ghcr.io'
            : _type == 1
                ? 'quay.io'
                : _url.text.trim();
    if (_name.text.trim().isEmpty || url.isEmpty) {
      setState(() => _error = 'Name and URL are required.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = (await ref.read(activeConnectionProvider.future))!.api;
      final registry = widget.registry;
      if (registry == null) {
        await api.createRegistry(
          name: _name.text.trim(),
          type: _type,
          url: url,
          username: _username.text.trim(),
          password: _password.text,
        );
      } else {
        await api.updateRegistry(
          registry.id,
          name: _name.text.trim(),
          url: url,
          username: _username.text.trim(),
          password: _password.text,
        );
      }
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
    final editing = widget.registry != null;
    final needsUrl = _type == 3 || _type == 4;
    return AlertDialog(
      title: Text(editing ? 'Edit registry' : 'Add registry'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_error != null) InlineError(message: _error!),
            if (!editing)
              LabeledDropdown<int>(
                label: 'Type',
                value: _type,
                items: [
                  for (final entry in _types.entries)
                    DropdownMenuItem(
                        value: entry.key, child: Text(entry.value)),
                ],
                onChanged: (value) => setState(() => _type = value ?? 3),
              ),
            LabeledTextField(label: 'Name', controller: _name),
            if (needsUrl || editing)
              LabeledTextField(
                label: 'URL',
                controller: _url,
                helperText: 'e.g. registry.example.com:5000',
              ),
            LabeledTextField(label: 'Username', controller: _username),
            LabeledTextField(
              label: editing
                  ? 'New password / token (optional)'
                  : 'Password / token',
              controller: _password,
              obscureText: true,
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
            onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
