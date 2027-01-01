import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/errors.dart';
import '../../core/formatters.dart';
import '../../core/state_tone.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';
import 'update_entry.dart';
import 'update_queue.dart';

/// "3 updated, 1 failed, 2 running".
String summarizeUpdates(List<UpdateEntry> entries) {
  int count(bool Function(UpdateEntry entry) test) =>
      entries.where(test).length;
  final done = count((e) => e.phase == UpdatePhase.done);
  final failed = count((e) => e.phase == UpdatePhase.failed);
  final active = count((e) => e.isActive);
  return [
    if (active > 0) '$active running',
    if (done > 0) '$done updated',
    if (failed > 0) '$failed not updated',
  ].join(', ');
}

/// Tells the queue when the app comes back from the background.
class UpdateWatcher extends ConsumerStatefulWidget {
  const UpdateWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<UpdateWatcher> createState() => _UpdateWatcherState();
}

class _UpdateWatcherState extends ConsumerState<UpdateWatcher>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` is only a glance at the control centre or a call.
    if (state == AppLifecycleState.resumed) {
      ref.read(updateQueueProvider.notifier).setForeground(true);
    } else if (state == AppLifecycleState.paused) {
      ref.read(updateQueueProvider.notifier).setForeground(false);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// One line on the dashboard and the container list while updates run, and
/// afterwards until they are cleared.
class UpdatesBanner extends ConsumerWidget {
  const UpdatesBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(currentUpdatesProvider);
    if (entries.isEmpty) return const SizedBox.shrink();
    final active = entries.any((entry) => entry.isActive);
    final tone = active
        ? StateTone.idle
        : (entries.any((entry) => entry.needsAttention)
            ? StateTone.bad
            : StateTone.good);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: tone.background(scheme),
      child: ListTile(
        leading: active
            ? const _Spinner()
            : Icon(
                tone == StateTone.good ? Icons.check_circle : Icons.error,
                color: tone.foreground(scheme),
              ),
        title: const Text('Container updates'),
        subtitle: Text(summarizeUpdates(entries)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/updates'),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) => const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.5),
      );
}

class UpdatesScreen extends ConsumerWidget {
  const UpdatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(updateQueueProvider);
    final entries = ref.watch(currentUpdatesProvider);
    final error = queue.error;
    final notifier = ref.read(updateQueueProvider.notifier);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Container updates'),
        actions: [
          if (entries.any((entry) => !entry.isActive) || error != null)
            IconButton(
              tooltip: 'Clear finished',
              icon: const Icon(Icons.clear_all),
              onPressed: () => unawaited(notifier.clearFinished()),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: notifier.look,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: InlineError(
                  message: 'The updates were not started, and nothing was '
                      'changed. '
                      '${error is AppError ? error.message : error}',
                ),
              ),
            if (entries.isNotEmpty || queue.handingOver)
              _Advice(
                handingOver: queue.handingOver,
                unconfirmed: queue.unconfirmed,
                needsApp: queue.needsApp,
                entries: entries,
              )
            else if (error == null)
              const Padding(
                padding: EdgeInsets.only(top: 48),
                child: EmptyState(
                  icon: Icons.system_update_alt,
                  title: 'No updates',
                  message: 'Container updates you start show up here.',
                ),
              ),
            for (final entry in entries) _EntryTile(entry: entry),
          ],
        ),
      ),
    );
  }
}

/// Whether the app may be closed now.
class _Advice extends StatelessWidget {
  const _Advice({
    required this.handingOver,
    required this.unconfirmed,
    required this.needsApp,
    required this.entries,
  });

  final bool handingOver;
  final bool unconfirmed;
  final bool needsApp;
  final List<UpdateEntry> entries;

  @override
  Widget build(BuildContext context) {
    final active = entries.any((entry) => entry.isActive);
    final (icon, tone, text) = handingOver
        ? (
            Icons.upload,
            StateTone.warn,
            'Handing the list to Portainer. Keep the app open for a moment.',
          )
        : active && unconfirmed
            ? (
                Icons.signal_wifi_bad,
                StateTone.warn,
                'The server isn\'t answering right now, so some updates may '
                    'not have arrived. Keep the app open until it does.',
              )
            : active && needsApp
                ? (
                    Icons.phonelink_ring,
                    StateTone.warn,
                    'Keep the app open. Portainer reaches this environment over '
                        'the network and can\'t wait for long downloads there, so '
                        'the app runs these updates itself.',
                  )
                : active
                    ? (
                        Icons.cloud_done_outlined,
                        StateTone.good,
                        'Portainer has the list. You can close the app; the '
                            'updates carry on, and the results are here when you '
                            'come back.',
                      )
                    : (
                        Icons.flag_outlined,
                        StateTone.idle,
                        'Finished: ${summarizeUpdates(entries)}.',
                      );
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      color: tone.background(scheme),
      child: ListTile(
        leading: Icon(icon, color: tone.foreground(scheme)),
        title: Text(text, style: TextStyle(color: tone.foreground(scheme))),
      ),
    );
  }
}

class _EntryTile extends ConsumerWidget {
  const _EntryTile({required this.entry});

  final UpdateEntry entry;

  String get _status => switch (entry.phase) {
        UpdatePhase.waiting => 'Waiting for its turn',
        UpdatePhase.running => entry.progress ??
            switch (entry.stage) {
              UpdateStage.downloaded => 'Downloaded, about to be replaced',
              UpdateStage.stopped ||
              UpdateStage.parked ||
              UpdateStage.replacing =>
                'Replacing the container…',
              _ => 'Downloading the new image…',
            },
        UpdatePhase.done =>
          entry.message ?? 'Updated ${formatRelative(entry.finishedAt)}',
        UpdatePhase.failed => entry.message ?? 'Not updated',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final failed = entry.phase == UpdatePhase.failed;
    return ListTile(
      leading: switch (entry.phase) {
        UpdatePhase.waiting => Icon(Icons.schedule, color: scheme.outline),
        UpdatePhase.running => const _Spinner(),
        UpdatePhase.done => entry.needsAttention
            ? Icon(Icons.warning_amber, color: scheme.error)
            : Icon(
                Icons.check_circle,
                color: StateTone.good.foreground(scheme),
              ),
        UpdatePhase.failed => Icon(Icons.error, color: scheme.error),
      },
      title: Text(entry.name),
      subtitle: Text('${entry.image}\n$_status'),
      isThreeLine: true,
      trailing: failed
          ? TextButton(
              onPressed: () => unawaited(
                ref.read(updateQueueProvider.notifier).retry(entry),
              ),
              child: const Text('Try again'),
            )
          : null,
      onTap: entry.phase == UpdatePhase.done && entry.newId != null
          ? () => context.push('/containers/${entry.newId}')
          : null,
    );
  }
}
