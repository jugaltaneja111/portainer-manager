import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';

enum HealthSeverity { critical, warning, info }

class HealthAlert {
  const HealthAlert({
    required this.key,
    required this.severity,
    required this.title,
    required this.message,
    this.route,
  });

  /// Stable identity, so the watcher only announces new problems.
  final String key;
  final HealthSeverity severity;
  final String title;
  final String message;
  final String? route;
}

/// Problems worth surfacing, worst first. Pure, so it is unit-tested.
List<HealthAlert> computeHealthAlerts({
  required List<Environment> environments,
  required List<ContainerSummary> containers,
}) {
  final alerts = <HealthAlert>[];
  for (final env in environments.where((env) => env.isDocker && !env.isUp)) {
    alerts.add(HealthAlert(
      key: 'env-down-${env.id}',
      severity: HealthSeverity.critical,
      title: 'Environment ${env.name} is down',
      message: 'Portainer cannot reach ${env.url}.',
      route: '/environments',
    ));
  }
  for (final container in containers) {
    final route = '/containers/${container.id}';
    if (container.health == 'unhealthy') {
      alerts.add(HealthAlert(
        key: 'unhealthy-${container.id}',
        severity: HealthSeverity.critical,
        title: '${container.name} is unhealthy',
        message: container.status,
        route: route,
      ));
    } else if (container.state == 'restarting') {
      alerts.add(HealthAlert(
        key: 'restarting-${container.id}',
        severity: HealthSeverity.critical,
        title: '${container.name} keeps restarting',
        message: container.status,
        route: route,
      ));
    } else if (container.state == 'dead') {
      alerts.add(HealthAlert(
        key: 'dead-${container.id}',
        severity: HealthSeverity.critical,
        title: '${container.name} is dead',
        message: 'Docker could not stop or remove it cleanly.',
        route: route,
      ));
    } else if (container.state == 'exited' &&
        _exitCode(container.status) != 0) {
      alerts.add(HealthAlert(
        key: 'exited-${container.id}',
        severity: HealthSeverity.warning,
        title: '${container.name} exited with an error',
        message: container.status,
        route: route,
      ));
    }
  }
  alerts.sort((a, b) => a.severity.index.compareTo(b.severity.index));
  return alerts;
}

/// "Exited (137) 2 hours ago" → 137. Null when there is no code.
int? _exitCode(String status) {
  final match = RegExp(r'Exited \((-?\d+)\)').firstMatch(status);
  return match == null ? null : int.tryParse(match.group(1)!);
}

final healthAlertsProvider = FutureProvider<List<HealthAlert>>((ref) async {
  final connection = await ref.watch(activeConnectionProvider.future);
  if (connection == null) return const [];
  final List<Environment> environments;
  try {
    environments = await connection.api.environments();
  } catch (error) {
    return [
      HealthAlert(
        key: 'unreachable',
        severity: HealthSeverity.critical,
        title: 'Portainer unreachable',
        message: mapError(error).message,
        route: '/profiles',
      ),
    ];
  }
  final active = await ref.watch(activeEnvironmentProvider.future);
  var containers = const <ContainerSummary>[];
  if (active != null && active.isUp) {
    try {
      containers = await connection.api.docker(active.id).containers();
    } catch (_) {
      // The environment alert (or the containers screen) covers this.
    }
  }
  return computeHealthAlerts(
    environments: environments,
    containers: containers,
  );
});
