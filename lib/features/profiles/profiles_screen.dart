import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';

class ProfilesScreen extends ConsumerWidget {
  const ProfilesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(profilesProvider);
    final active = ref.watch(activeProfileProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Server profiles'),
        actions: [
          IconButton(
            tooltip: 'Add server',
            onPressed: () => context.push('/profiles/edit'),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: profiles.isEmpty
          ? EmptyState(
              icon: Icons.dns_outlined,
              title: 'No servers yet',
              message: 'Add the address of your Portainer (for example '
                  'https://192.168.1.10:9443) with your Portainer login or an '
                  'access token.',
              action: FilledButton.icon(
                onPressed: () => context.push('/profiles/edit'),
                icon: const Icon(Icons.add),
                label: const Text('Add server'),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: profiles.length,
              itemBuilder: (context, index) {
                final profile = profiles[index];
                final isActive = profile.id == active?.id;
                return Card(
                  margin:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isActive
                          ? Theme.of(context).colorScheme.primaryContainer
                          : null,
                      child: Icon(
                        isActive ? Icons.check : Icons.dns_outlined,
                      ),
                    ),
                    title: Text(profile.name),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(profile.subtitle),
                        if (profile.lastConnectedAt != null)
                          Text(
                            'Last connected ${formatRelative(profile.lastConnectedAt)}'
                            '${profile.lastVersion == null ? '' : ' · ${profile.lastVersion}'}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
                    isThreeLine: profile.lastConnectedAt != null,
                    trailing: PopupMenuButton<String>(
                      onSelected: (value) async {
                        switch (value) {
                          case 'activate':
                            await ref
                                .read(settingsProvider.notifier)
                                .setActiveProfile(profile.id);
                            if (context.mounted) context.go('/');
                          case 'edit':
                            if (context.mounted) {
                              context.push('/profiles/edit', extra: profile);
                            }
                          case 'delete':
                            final confirmed = await confirmAction(
                              context,
                              title: 'Delete profile',
                              message:
                                  'Remove "${profile.name}" and its stored password or token?',
                              confirmLabel: 'Delete',
                              destructive: true,
                            );
                            if (!confirmed) return;
                            try {
                              final wasActive = profile.id == active?.id;
                              await ref
                                  .read(profilesProvider.notifier)
                                  .remove(profile.id);
                              if (wasActive) {
                                final remaining = ref.read(profilesProvider);
                                await ref
                                    .read(settingsProvider.notifier)
                                    .setActiveProfile(
                                      remaining.isEmpty
                                          ? null
                                          : remaining.first.id,
                                    );
                              }
                            } catch (error) {
                              if (context.mounted) {
                                showErrorSnack(context, error);
                              }
                            }
                        }
                      },
                      itemBuilder: (context) => [
                        if (!isActive)
                          const PopupMenuItem(
                            value: 'activate',
                            child: Text('Use this server'),
                          ),
                        const PopupMenuItem(
                          value: 'edit',
                          child: Text('Edit'),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete'),
                        ),
                      ],
                    ),
                    onTap: () async {
                      await ref
                          .read(settingsProvider.notifier)
                          .setActiveProfile(profile.id);
                      if (context.mounted) context.go('/');
                    },
                  ),
                );
              },
            ),
    );
  }
}
