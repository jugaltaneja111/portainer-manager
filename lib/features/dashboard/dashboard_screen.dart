import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/breakpoints.dart';
import '../../core/formatters.dart';
import '../../data/models/models.dart';
import '../../widgets/async_view.dart';
import '../../widgets/auto_refresh.dart';
import '../../widgets/form_fields.dart';
import '../environments/environment_picker.dart';
import '../containers/image_updates.dart';
import '../health/health_banner.dart';
import '../updates/updates_screen.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final environment = ref.watch(activeEnvironmentProvider);

    Future<void> refresh() async {
      ref.invalidate(environmentsProvider);
      refreshEnvironmentData(ref);
      ref.invalidate(systemVersionProvider);
      try {
        await ref.read(dashboardProvider.future);
      } catch (_) {
        // The error is shown by the dashboard itself.
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const EnvironmentTitle('Dashboard'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: AutoRefresh(
        providers: [dashboardProvider],
        child: RefreshIndicator(
          onRefresh: refresh,
          child: AsyncView(
            value: environment,
            onRetry: refresh,
            builder: (context, env) => env == null
                ? ListView(
                    children: [
                      const SizedBox(height: 48),
                      EmptyState(
                        icon: Icons.hub_outlined,
                        title: 'No Docker environment',
                        message:
                            'This Portainer has no standalone Docker environment the '
                            'app can manage. Swarm and Kubernetes are not supported.',
                        action: OutlinedButton(
                          onPressed: () => context.push('/environments'),
                          child: const Text('Show environments'),
                        ),
                      ),
                    ],
                  )
                : _DashboardBody(environment: env),
          ),
        ),
      ),
    );
  }
}

class _DashboardBody extends ConsumerWidget {
  const _DashboardBody({required this.environment});

  final Environment environment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dashboard = ref.watch(dashboardProvider);
    final info = ref.watch(dockerInfoProvider);
    final disk = ref.watch(diskUsageProvider);
    final version = ref.watch(systemVersionProvider).value;
    final columns = context.isWide ? 4 : (context.isTablet ? 3 : 2);

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (!environment.isUp)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: InlineError(
              message: 'Portainer reports this environment as down. The '
                  'numbers below may be missing or out of date.',
            ),
          ),
        const HealthBanner(),
        const UpdatesBanner(),
        const ImageUpdatesBanner(),
        dashboard.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (error, _) => ErrorStateView(
            error: error,
            onRetry: () => ref.invalidate(dashboardProvider),
          ),
          data: (data) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: GridView.count(
              crossAxisCount: columns,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: 1.6,
              children: [
                _Tile(
                  icon: Icons.view_in_ar,
                  label: 'Containers',
                  value: '${data.totalContainers}',
                  detail: '${data.running} running · ${data.stopped} stopped'
                      '${data.unhealthy > 0 ? ' · ${data.unhealthy} unhealthy' : ''}',
                  warn: data.unhealthy > 0,
                  onTap: () => context.go('/containers'),
                ),
                _Tile(
                  icon: Icons.layers,
                  label: 'Stacks',
                  value: '${data.stacks}',
                  onTap: () => context.go('/stacks'),
                ),
                _Tile(
                  icon: Icons.album,
                  label: 'Images',
                  value: '${data.images}',
                  detail: formatBytes(data.imagesSize),
                  onTap: () => context.go('/images'),
                ),
                _Tile(
                  icon: Icons.storage,
                  label: 'Volumes',
                  value: '${data.volumes}',
                  onTap: () => context.push('/volumes'),
                ),
                _Tile(
                  icon: Icons.lan_outlined,
                  label: 'Networks',
                  value: '${data.networks}',
                  onTap: () => context.push('/networks'),
                ),
                _Tile(
                  icon: Icons.favorite_border,
                  label: 'Healthy',
                  value: '${data.healthy}',
                  detail: data.unhealthy > 0
                      ? '${data.unhealthy} unhealthy'
                      : 'with a health check',
                  warn: data.unhealthy > 0,
                  onTap: () => context.go('/containers'),
                ),
              ],
            ),
          ),
        ),
        info.maybeWhen(
          data: (info) => SectionCard(
            title: 'Host',
            subtitle: info.name,
            children: [
              InfoRow(label: 'Docker', value: info.serverVersion),
              InfoRow(label: 'OS', value: info.operatingSystem),
              InfoRow(
                label: 'Kernel / arch',
                value: '${info.kernelVersion} · ${info.architecture}',
              ),
              InfoRow(
                label: 'Resources',
                value: '${info.cpus} CPU · ${formatBytes(info.memory)}',
              ),
              InfoRow(
                label: 'Storage / logging',
                value: '${info.storageDriver} · ${info.loggingDriver}',
              ),
              InfoRow(label: 'Root dir', value: info.dockerRootDir),
            ],
          ),
          orElse: () => const SizedBox.shrink(),
        ),
        disk.maybeWhen(
          data: (disk) => SectionCard(
            title: 'Disk usage',
            subtitle: '${formatBytes(disk.total)} in total',
            children: [
              InfoRow(
                label: 'Images',
                value:
                    '${formatBytes(disk.imagesSize)} (${formatBytes(disk.imagesReclaimable)} unused)',
              ),
              InfoRow(
                label: 'Containers',
                value: formatBytes(disk.containersSize),
              ),
              InfoRow(label: 'Volumes', value: formatBytes(disk.volumesSize)),
              InfoRow(
                label: 'Build cache',
                value: formatBytes(disk.buildCacheSize),
              ),
            ],
          ),
          orElse: () => const SizedBox.shrink(),
        ),
        if (version != null)
          SectionCard(
            title: 'Portainer',
            children: [
              InfoRow(
                label: 'Version',
                value: '${version.serverVersion} ${version.edition}'
                    '${version.support == null ? '' : ' (${version.support})'}',
              ),
              if (version.updateAvailable)
                InfoRow(
                  label: 'Update',
                  value:
                      '${version.latestVersion ?? 'A newer version'} is available',
                  valueColor: Theme.of(context).colorScheme.primary,
                ),
            ],
          ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.label,
    required this.value,
    this.detail,
    this.warn = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? detail;
  final bool warn;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      color: warn ? scheme.errorContainer : null,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(icon, size: 18, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      style: theme.textTheme.labelLarge,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              Text(value, style: theme.textTheme.headlineSmall),
              Text(
                detail ?? '',
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
