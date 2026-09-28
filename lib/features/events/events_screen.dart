import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';

class EventsScreen extends ConsumerStatefulWidget {
  const EventsScreen({super.key});

  @override
  ConsumerState<EventsScreen> createState() => _EventsScreenState();
}

class _EventsScreenState extends ConsumerState<EventsScreen> {
  static const int _max = 500;

  final List<DockerEvent> _events = [];
  CancelToken? _cancel;
  StreamSubscription<DockerEvent>? _subscription;
  String? _error;
  String? _type;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _cancel?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    _subscription?.cancel();
    _cancel?.cancel();
    setState(() => _error = null);
    try {
      final env = await requireEnvironmentFor(ref);
      final cancel = CancelToken();
      _cancel = cancel;
      // The last hour first, then live.
      final stream = await env.docker.events(
        cancelToken: cancel,
        since: DateTime.now().subtract(const Duration(hours: 1)),
      );
      _subscription = stream.listen(
        (event) {
          if (!mounted) return;
          setState(() {
            _events.insert(0, event);
            if (_events.length > _max) _events.removeLast();
          });
        },
        onError: (Object error) {
          if (error is DioException && CancelToken.isCancel(error)) return;
          if (mounted) setState(() => _error = mapError(error).message);
        },
      );
    } catch (error) {
      if (mounted) setState(() => _error = mapError(error).message);
    }
  }

  IconData _icon(DockerEvent event) => switch (event.type) {
        'container' => Icons.view_in_ar_outlined,
        'image' => Icons.album_outlined,
        'volume' => Icons.storage,
        'network' => Icons.lan_outlined,
        _ => Icons.bolt_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final types = {for (final e in _events) e.type}.toList()..sort();
    final visible = _type == null
        ? _events
        : _events.where((e) => e.type == _type).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Events'),
        actions: [
          IconButton(
            tooltip: 'Restart feed',
            icon: const Icon(Icons.refresh),
            onPressed: () {
              setState(_events.clear);
              _start();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(message: _error!),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: FilterChip(
                    label: const Text('All'),
                    selected: _type == null,
                    onSelected: (_) => setState(() => _type = null),
                  ),
                ),
                for (final type in types)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(type),
                      selected: _type == type,
                      onSelected: (_) => setState(() => _type = type),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? const EmptyState(
                    icon: Icons.bolt_outlined,
                    title: 'Waiting for events',
                    message: 'Start, stop or pull something to see it here.',
                  )
                : ListView.builder(
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final event = visible[index];
                      return ListTile(
                        dense: true,
                        leading: Icon(_icon(event)),
                        title: Text('${event.type} ${event.action}'),
                        subtitle: Text(event.actorName),
                        trailing: Text(
                          formatClock(event.time),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
