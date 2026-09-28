import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../core/errors.dart';
import '../../core/formatters.dart';
import '../../core/http_client.dart';
import '../../core/settings.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';

/// Keeps memory bounded while following a chatty container.
const int kMaxLogLines = 10000;

class LogsScreen extends ConsumerStatefulWidget {
  const LogsScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends ConsumerState<LogsScreen> {
  final List<LogLine> _lines = [];
  final ScrollController _scroll = ScrollController();
  final TextEditingController _search = TextEditingController();

  CancelToken? _cancel;
  StreamSubscription<LogLine>? _subscription;
  bool _follow = true;
  bool _loading = true;
  bool _stickToBottom = true;
  bool _showSearch = false;
  bool _wrap = true;
  AppError? _error;
  late int _tail;
  late bool _timestamps;
  String? _name;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _tail = settings.logTail;
    _timestamps = settings.logTimestamps;
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _stop();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final atBottom =
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 48;
    if (atBottom != _stickToBottom) setState(() => _stickToBottom = atBottom);
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    _cancel?.cancel();
    _cancel = null;
  }

  Future<void> _load() async {
    _stop();
    setState(() {
      _loading = true;
      _error = null;
      _lines.clear();
    });
    try {
      final env = await requireEnvironmentFor(ref);
      final details =
          await ref.read(containerDetailsProvider(widget.id).future);
      _name = details.name;
      if (_follow) {
        final cancel = CancelToken();
        _cancel = cancel;
        final stream = await env.docker.followLogs(
          widget.id,
          tty: details.tty,
          cancelToken: cancel,
          tail: _tail,
          timestamps: _timestamps,
        );
        if (!mounted) return;
        setState(() => _loading = false);
        _subscription = stream.listen(
          _append,
          onError: (Object error) {
            if (!mounted ||
                (error is DioException && CancelToken.isCancel(error))) {
              return;
            }
            setState(() => _error = mapError(error));
          },
          onDone: () {
            if (mounted && _follow) setState(() => _follow = false);
          },
        );
      } else {
        final lines = await env.docker.logs(
          widget.id,
          tty: details.tty,
          tail: _tail,
          timestamps: _timestamps,
        );
        if (!mounted) return;
        setState(() {
          _lines.addAll(lines);
          _loading = false;
        });
        _jumpToBottom();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = mapError(error);
      });
    }
  }

  /// Lines arrive one by one; batching them into a frame keeps scrolling smooth.
  final List<LogLine> _pending = [];
  bool _flushScheduled = false;

  void _append(LogLine line) {
    _pending.add(line);
    if (_flushScheduled) return;
    _flushScheduled = true;
    Future<void>.delayed(const Duration(milliseconds: 100), () {
      _flushScheduled = false;
      if (!mounted) return;
      setState(() {
        _lines.addAll(_pending);
        _pending.clear();
        if (_lines.length > kMaxLogLines) {
          _lines.removeRange(0, _lines.length - kMaxLogLines);
        }
      });
      if (_stickToBottom) _jumpToBottom();
    });
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  List<LogLine> get _visible {
    final needle = _search.text.trim().toLowerCase();
    if (needle.isEmpty) return _lines;
    return _lines
        .where((line) => line.text.toLowerCase().contains(needle))
        .toList(growable: false);
  }

  Future<void> _share() async {
    final text = _lines
        .map((line) => [
              if (line.timestamp != null) line.timestamp!.toIso8601String(),
              line.text,
            ].join(' '))
        .join('\n');
    if (text.isEmpty) {
      showMessage(context, 'No log lines to share.');
      return;
    }
    final name = _name ?? shortId(widget.id);
    await SharePlus.instance.share(ShareParams(
      files: [
        XFile.fromData(
          utf8.encode(text),
          mimeType: 'text/plain',
          name: '$name.log',
        ),
      ],
      fileNameOverrides: ['$name.log'],
      subject: 'Logs of $name',
    ));
  }

  Future<void> _pickTail() async {
    final value = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Lines to load'),
        children: [
          for (final option in [...kLogTailOptions, 0])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(option),
              child: Text(option == 0 ? 'All (can be slow)' : 'Last $option'),
            ),
        ],
      ),
    );
    if (value == null || value == _tail) return;
    _tail = value;
    if (value != 0) ref.read(settingsProvider.notifier).setLogTail(value);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visible = _visible;
    final errorColor = theme.colorScheme.error;
    final background = theme.brightness == Brightness.dark
        ? const Color(0xFF111316)
        : const Color(0xFFF6F7F9);

    return Scaffold(
      appBar: AppBar(
        title: _showSearch
            ? TextField(
                controller: _search,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: 'Filter lines',
                  border: InputBorder.none,
                ),
              )
            : Text(_name == null ? 'Logs' : 'Logs · $_name'),
        actions: [
          IconButton(
            tooltip: _showSearch ? 'Close filter' : 'Filter',
            icon: Icon(_showSearch ? Icons.search_off : Icons.search),
            onPressed: () => setState(() {
              _showSearch = !_showSearch;
              if (!_showSearch) _search.clear();
            }),
          ),
          IconButton(
            tooltip: _follow ? 'Pause' : 'Follow',
            icon: Icon(_follow
                ? Icons.pause_circle_outline
                : Icons.play_circle_outline),
            onPressed: () {
              setState(() => _follow = !_follow);
              if (_follow) {
                _load();
              } else {
                _stop();
              }
            },
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              switch (value) {
                case 'timestamps':
                  _timestamps = !_timestamps;
                  ref
                      .read(settingsProvider.notifier)
                      .setLogTimestamps(_timestamps);
                  _load();
                case 'wrap':
                  setState(() => _wrap = !_wrap);
                case 'tail':
                  _pickTail();
                case 'reload':
                  _load();
                case 'clear':
                  setState(_lines.clear);
                case 'share':
                  _share();
              }
            },
            itemBuilder: (context) => [
              CheckedPopupMenuItem(
                value: 'timestamps',
                checked: _timestamps,
                child: const Text('Timestamps'),
              ),
              CheckedPopupMenuItem(
                value: 'wrap',
                checked: _wrap,
                child: const Text('Wrap lines'),
              ),
              PopupMenuItem(
                value: 'tail',
                child: Text('Lines: ${_tail == 0 ? 'all' : _tail}'),
              ),
              const PopupMenuItem(value: 'reload', child: Text('Reload')),
              const PopupMenuItem(value: 'clear', child: Text('Clear view')),
              const PopupMenuItem(value: 'share', child: Text('Share / save')),
            ],
          ),
        ],
      ),
      floatingActionButton: _stickToBottom || visible.isEmpty
          ? null
          : FloatingActionButton.small(
              tooltip: 'Jump to latest',
              onPressed: () {
                setState(() => _stickToBottom = true);
                _jumpToBottom();
              },
              child: const Icon(Icons.arrow_downward),
            ),
      body: Column(
        children: [
          if (_follow && !_loading && _error == null)
            const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Material(
              color: theme.colorScheme.errorContainer,
              child: ListTile(
                dense: true,
                title: Text(_error!.message),
                trailing:
                    TextButton(onPressed: _load, child: const Text('Retry')),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : visible.isEmpty
                    ? EmptyState(
                        icon: Icons.article_outlined,
                        title: _lines.isEmpty
                            ? 'No output yet'
                            : 'No matching lines',
                      )
                    : Container(
                        color: background,
                        child: _wrap
                            ? _list(visible, errorColor)
                            : SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: SizedBox(
                                  width: 1600,
                                  child: _list(visible, errorColor),
                                ),
                              ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _list(List<LogLine> visible, Color errorColor) {
    return SelectionArea(
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 72),
        itemCount: visible.length,
        itemBuilder: (context, index) {
          final line = visible[index];
          return Text.rich(
            TextSpan(children: [
              if (line.timestamp != null)
                TextSpan(
                  text: '${formatClock(line.timestamp)} ',
                  style:
                      TextStyle(color: Theme.of(context).colorScheme.outline),
                ),
              TextSpan(
                text: stripAnsi(line.text),
                style: line.stderr ? TextStyle(color: errorColor) : null,
              ),
            ]),
            style: AppTheme.mono,
            softWrap: _wrap,
          );
        },
      ),
    );
  }
}

/// Drops ANSI colour/cursor escapes that many images print.
String stripAnsi(String text) =>
    text.replaceAll(RegExp(r'\x1B\[[0-9;?]*[ -/]*[@-~]'), '');
