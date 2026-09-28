import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/router.dart';
import 'health_alerts.dart';

/// Polls the health checks while the app is in the foreground and shows a
/// snack bar when a new critical problem appears. In-app only: a free Apple
/// ID has no push notifications.
class HealthWatcher extends ConsumerStatefulWidget {
  const HealthWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<HealthWatcher> createState() => _HealthWatcherState();
}

class _HealthWatcherState extends ConsumerState<HealthWatcher>
    with WidgetsBindingObserver {
  static const Duration _interval = Duration(seconds: 60);

  Timer? _timer;
  Set<String>? _known;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(_interval, (_) {
      if (_foreground && ref.read(settingsProvider).healthAlerts) {
        ref.invalidate(healthAlertsProvider);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
  }

  void _onAlerts(List<HealthAlert> alerts) {
    final critical = alerts
        .where((alert) => alert.severity == HealthSeverity.critical)
        .toList(growable: false);
    final keys = critical.map((alert) => alert.key).toSet();
    final known = _known;
    _known = keys;
    // The first result is the baseline; only later changes are announced.
    if (known == null || !ref.read(settingsProvider).healthAlerts) return;
    final fresh =
        critical.where((alert) => !known.contains(alert.key)).toList();
    if (fresh.isEmpty) return;
    final messenger = scaffoldMessengerKey.currentState;
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          fresh.length == 1
              ? fresh.first.title
              : '${fresh.length} new problems: ${fresh.first.title}, …',
        ),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
          label: 'Show',
          onPressed: () => ref.read(routerProvider).push(
                fresh.length == 1 && fresh.first.route != null
                    ? fresh.first.route!
                    : '/health',
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeProfileProvider, (previous, next) => _known = null);
    ref.listen(healthAlertsProvider, (previous, next) {
      final alerts = next.value;
      if (alerts != null && !next.isLoading) _onAlerts(alerts);
    });
    return widget.child;
  }
}
