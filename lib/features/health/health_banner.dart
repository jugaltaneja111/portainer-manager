import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'health_alerts.dart';

/// One line on the dashboard when something needs attention.
class HealthBanner extends ConsumerWidget {
  const HealthBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(healthAlertsProvider).value ?? const [];
    if (alerts.isEmpty) return const SizedBox.shrink();
    final critical =
        alerts.where((a) => a.severity == HealthSeverity.critical).length;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: critical > 0 ? scheme.errorContainer : scheme.tertiaryContainer,
      child: ListTile(
        leading: Icon(
          critical > 0 ? Icons.error : Icons.warning_amber,
          color: critical > 0
              ? scheme.onErrorContainer
              : scheme.onTertiaryContainer,
        ),
        title: Text(
          alerts.length == 1
              ? alerts.first.title
              : '${alerts.length} issues need attention',
        ),
        subtitle: alerts.length == 1 ? Text(alerts.first.message) : null,
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/health'),
      ),
    );
  }
}
