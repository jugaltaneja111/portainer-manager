import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

import '../app/providers.dart';
import '../core/settings.dart';

/// Re-fetches [providers] every `settings.autoRefresh` while this widget is
/// on screen and the app is in the foreground.
class AutoRefresh extends ConsumerStatefulWidget {
  const AutoRefresh({
    super.key,
    required this.providers,
    required this.child,
    this.interval,
  });

  final List<ProviderOrFamily> providers;
  final Widget child;

  /// Overrides the app setting (e.g. a faster tick on a detail screen).
  final Duration? interval;

  @override
  ConsumerState<AutoRefresh> createState() => _AutoRefreshState();
}

class _AutoRefreshState extends ConsumerState<AutoRefresh>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground && !_foreground) _tick();
    _foreground = foreground;
  }

  void _schedule(Duration interval) {
    _timer?.cancel();
    if (interval == Duration.zero) return;
    _timer = Timer.periodic(interval, (_) => _tick());
  }

  void _tick() {
    if (!mounted || !_foreground) return;
    for (final provider in widget.providers) {
      ref.invalidate(provider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Duration interval = widget.interval ??
        ref.watch(settingsProvider.select((AppSettings s) => s.autoRefresh));
    if (_lastInterval != interval) {
      _lastInterval = interval;
      _schedule(interval);
    }
    return widget.child;
  }

  Duration? _lastInterval;
}
