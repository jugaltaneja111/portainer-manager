import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/app_info.dart';
import '../core/formatters.dart';
import 'providers.dart';

class MoreScreen extends ConsumerWidget {
  const MoreScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(activeProfileProvider);
    final me = ref.watch(meProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final env = ref.watch(activeEnvironmentProvider).value;

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          Card(
            margin: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: ListTile(
              leading: CircleAvatar(
                child: Icon(me.hasError ? Icons.cloud_off : Icons.cloud_done),
              ),
              title: Text(profile?.name ?? 'No server selected'),
              subtitle: Text(
                [
                  profile?.subtitle,
                  if (me.value != null) me.value!.roleLabel,
                  if (env != null) 'environment ${env.name}',
                ].whereType<String>().join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/profiles'),
            ),
          ),
          const _Header('Docker'),
          _Tile(Icons.storage, 'Volumes', 'Create, inspect, prune',
              () => context.push('/volumes')),
          _Tile(Icons.lan_outlined, 'Networks', 'Create, connect, prune',
              () => context.push('/networks')),
          _Tile(
              Icons.apps_outlined,
              'App templates',
              'Deploy containers and stacks from templates',
              () => context.push('/templates')),
          _Tile(Icons.bolt_outlined, 'Events', 'Live Docker event feed',
              () => context.push('/events')),
          _Tile(Icons.hub_outlined, 'Environments', 'Switch, rename, snapshot',
              () => context.push('/environments')),
          _Tile(
              Icons.monitor_heart_outlined,
              'Health',
              'Unhealthy, restarting or failed containers',
              () => context.push('/health')),
          const _Header('Portainer'),
          _Tile(
              Icons.inventory_2_outlined,
              'Registries',
              'Private registry credentials',
              () => context.push('/registries')),
          _Tile(Icons.key_outlined, 'My account', 'Password and access tokens',
              () => context.push('/account')),
          if (isAdmin) ...[
            _Tile(
                Icons.people_outline,
                'Users & teams',
                'Accounts, roles, team membership',
                () => context.push('/users')),
            _Tile(
                Icons.tune,
                'Portainer settings',
                'Snapshot interval, session timeout, templates URL',
                () => context.push('/portainer-settings')),
            _Tile(
                Icons.backup_outlined,
                'Backup',
                'Download a backup of Portainer\'s data',
                () => context.push('/backup')),
          ],
          const _Header('App'),
          _Tile(
              Icons.settings_outlined,
              'App settings',
              'Theme, refresh interval, logs, alerts',
              () => context.push('/settings')),
          _Tile(Icons.info_outline, 'About $kAppName', 'Version and links',
              () => context.push('/about')),
          if (profile?.lastConnectedAt != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              child: Text(
                'Last connected ${formatRelative(profile!.lastConnectedAt)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.titleSmall),
      );
}

class _Tile extends StatelessWidget {
  const _Tile(this.icon, this.title, this.subtitle, this.onTap);

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
