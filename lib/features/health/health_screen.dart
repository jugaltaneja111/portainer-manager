import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/async_view.dart';
import 'health_alerts.dart';

class HealthScreen extends ConsumerWidget {
  const HealthScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(healthAlertsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Health'),
        actions: [
          IconButton(
            tooltip: 'Check again',
            onPressed: () => ref.invalidate(healthAlertsProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(healthAlertsProvider);
          await ref.read(healthAlertsProvider.future);
        },
        child: AsyncView<List<HealthAlert>>(
          value: alerts,
          onRetry: () => ref.invalidate(healthAlertsProvider),
          isEmpty: (list) => list.isEmpty,
          empty: ListView(
            children: const [
              SizedBox(height: 48),
              EmptyState(
                icon: Icons.verified_outlined,
                title: 'All good',
                message: 'Every environment is up and no container is '
                    'unhealthy, restarting or failed.',
              ),
            ],
          ),
          builder: (context, list) => ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              for (final alert in list) HealthAlertCard(alert: alert),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'Checks run while the app is open. Push notifications need a '
                  'paid Apple developer account, so there are none.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HealthAlertCard extends StatelessWidget {
  const HealthAlertCard({super.key, required this.alert});

  final HealthAlert alert;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, color) = switch (alert.severity) {
      HealthSeverity.critical => (Icons.error, scheme.error),
      HealthSeverity.warning => (Icons.warning_amber, const Color(0xFFE0A100)),
      HealthSeverity.info => (Icons.info_outline, scheme.primary),
    };
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(alert.title),
        subtitle: Text(alert.message),
        trailing: alert.route == null ? null : const Icon(Icons.chevron_right),
        onTap: alert.route == null ? null : () => context.push(alert.route!),
      ),
    );
  }
}
