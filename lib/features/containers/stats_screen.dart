import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/breakpoints.dart';
import '../../core/errors.dart';
import '../../core/formatters.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/form_fields.dart';

/// Two minutes at Docker's one sample per second.
const int kStatsWindow = 120;

/// Per-second rates between two cumulative samples.
class StatsRate {
  const StatsRate({
    required this.rx,
    required this.tx,
    required this.read,
    required this.write,
  });

  final double rx;
  final double tx;
  final double read;
  final double write;

  static StatsRate between(StatsSample previous, StatsSample current) {
    var seconds =
        current.time.difference(previous.time).inMilliseconds / 1000.0;
    if (seconds <= 0) seconds = 1;
    double rate(int a, int b) => math.max(0, (b - a) / seconds);
    return StatsRate(
      rx: rate(previous.networkRx, current.networkRx),
      tx: rate(previous.networkTx, current.networkTx),
      read: rate(previous.blockRead, current.blockRead),
      write: rate(previous.blockWrite, current.blockWrite),
    );
  }
}

class StatsScreen extends ConsumerStatefulWidget {
  const StatsScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends ConsumerState<StatsScreen> {
  final List<StatsSample> _samples = [];
  final List<StatsRate> _rates = [];
  CancelToken? _cancel;
  StreamSubscription<StatsSample>? _subscription;
  AppError? _error;
  bool _paused = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    _cancel?.cancel();
    _cancel = null;
  }

  Future<void> _start() async {
    _stop();
    setState(() => _error = null);
    try {
      final env = await requireEnvironmentFor(ref);
      final cancel = CancelToken();
      _cancel = cancel;
      final stream =
          await env.docker.statsStream(widget.id, cancelToken: cancel);
      _subscription = stream.listen(
        _add,
        onError: (Object error) {
          if (error is DioException && CancelToken.isCancel(error)) return;
          if (mounted) setState(() => _error = mapError(error));
        },
        onDone: () {
          if (mounted && !_paused) {
            setState(() => _error = const AppError(
                  AppErrorKind.unknown,
                  'The stats stream ended. Is the container still running?',
                ));
          }
        },
      );
    } catch (error) {
      if (mounted) setState(() => _error = mapError(error));
    }
  }

  void _add(StatsSample sample) {
    if (!mounted) return;
    setState(() {
      if (_samples.isNotEmpty) {
        _rates.add(StatsRate.between(_samples.last, sample));
        if (_rates.length > kStatsWindow) _rates.removeAt(0);
      }
      _samples.add(sample);
      if (_samples.length > kStatsWindow) _samples.removeAt(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final latest = _samples.isEmpty ? null : _samples.last;
    final rate = _rates.isEmpty ? null : _rates.last;
    final scheme = Theme.of(context).colorScheme;
    final charts = [
      _ChartCard(
        title: 'CPU',
        value: formatPercentValue(latest?.cpuPercent),
        series: [
          _Series(
            _samples.map((s) => s.cpuPercent).toList(),
            scheme.primary,
          ),
        ],
        format: (v) => '${v.toStringAsFixed(0)}%',
      ),
      _ChartCard(
        title: 'Memory',
        value: latest == null
            ? '–'
            : '${formatBytes(latest.memoryUsage)}'
                '${latest.memoryLimit > 0 ? ' / ${formatBytes(latest.memoryLimit)}' : ''}',
        series: [
          _Series(
            _samples.map((s) => s.memoryUsage.toDouble()).toList(),
            scheme.tertiary,
          ),
        ],
        format: (v) => formatBytes(v, digits: 0),
      ),
      _ChartCard(
        title: 'Network',
        value: rate == null
            ? '–'
            : '↓ ${formatBytesPerSecond(rate.rx)}  ↑ ${formatBytesPerSecond(rate.tx)}',
        series: [
          _Series(_rates.map((r) => r.rx).toList(), scheme.primary),
          _Series(_rates.map((r) => r.tx).toList(), scheme.secondary),
        ],
        format: (v) => formatBytes(v, digits: 0),
      ),
      _ChartCard(
        title: 'Block I/O',
        value: rate == null
            ? '–'
            : 'R ${formatBytesPerSecond(rate.read)}  W ${formatBytesPerSecond(rate.write)}',
        series: [
          _Series(_rates.map((r) => r.read).toList(), scheme.primary),
          _Series(_rates.map((r) => r.write).toList(), scheme.error),
        ],
        format: (v) => formatBytes(v, digits: 0),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Live stats'),
        actions: [
          IconButton(
            tooltip: _paused ? 'Resume' : 'Pause',
            icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
            onPressed: () {
              setState(() => _paused = !_paused);
              if (_paused) {
                _stop();
              } else {
                _start();
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(message: _error!.message),
            ),
          if (latest == null && _error == null)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (latest != null) ...[
            if (context.isTablet)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Wrap(
                  children: [
                    for (final chart in charts)
                      SizedBox(
                        width: (MediaQuery.sizeOf(context).width - 120) / 2,
                        child: chart,
                      ),
                  ],
                ),
              )
            else
              ...charts,
            SectionCard(
              title: 'Now',
              children: [
                InfoRow(label: 'Processes', value: '${latest.pids}'),
                InfoRow(
                  label: 'Memory',
                  value: formatPercentValue(latest.memoryPercent),
                ),
                InfoRow(
                  label: 'Network total',
                  value:
                      '↓ ${formatBytes(latest.networkRx)}  ↑ ${formatBytes(latest.networkTx)}',
                ),
                InfoRow(
                  label: 'Disk total',
                  value:
                      'R ${formatBytes(latest.blockRead)}  W ${formatBytes(latest.blockWrite)}',
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Series {
  const _Series(this.values, this.color);

  final List<double> values;
  final Color color;
}

class _ChartCard extends StatelessWidget {
  const _ChartCard({
    required this.title,
    required this.value,
    required this.series,
    required this.format,
  });

  final String title;
  final String value;
  final List<_Series> series;
  final String Function(double) format;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var maxY = 0.0;
    for (final s in series) {
      for (final v in s.values) {
        if (v > maxY) maxY = v;
      }
    }
    maxY = maxY <= 0 ? 1 : maxY * 1.15;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const Spacer(),
                Flexible(
                  child: Text(
                    value,
                    style: theme.textTheme.bodyMedium,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 120,
              child: LineChart(
                LineChartData(
                  minY: 0,
                  maxY: maxY,
                  minX: 0,
                  maxX: (kStatsWindow - 1).toDouble(),
                  clipData: const FlClipData.all(),
                  lineTouchData: const LineTouchData(enabled: false),
                  gridData: FlGridData(
                    drawVerticalLine: false,
                    horizontalInterval: maxY / 3,
                    getDrawingHorizontalLine: (_) => FlLine(
                      color: theme.colorScheme.outlineVariant,
                      strokeWidth: 0.5,
                    ),
                  ),
                  borderData: FlBorderData(show: false),
                  titlesData: FlTitlesData(
                    topTitles: const AxisTitles(),
                    rightTitles: const AxisTitles(),
                    bottomTitles: const AxisTitles(),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        reservedSize: 52,
                        interval: maxY / 3,
                        getTitlesWidget: (value, meta) => Text(
                          format(value),
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                    ),
                  ),
                  lineBarsData: [
                    for (final s in series)
                      LineChartBarData(
                        // Right-aligned so the newest sample is at the edge.
                        spots: [
                          for (var i = 0; i < s.values.length; i++)
                            FlSpot(
                              (kStatsWindow - s.values.length + i).toDouble(),
                              s.values[i],
                            ),
                        ],
                        isCurved: false,
                        color: s.color,
                        barWidth: 2,
                        dotData: const FlDotData(show: false),
                        belowBarData: BarAreaData(
                          show: series.length == 1,
                          color: s.color.withValues(alpha: 0.15),
                        ),
                      ),
                  ],
                ),
                duration: Duration.zero,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
