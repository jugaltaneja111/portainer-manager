import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../core/http_client.dart';
import '../../data/api/exec_socket.dart';
import '../../widgets/form_fields.dart';

class ConsoleOptions {
  const ConsoleOptions({
    this.command = const ['/bin/sh'],
    this.user = '',
    this.attach = false,
  });

  final List<String> command;
  final String user;

  /// Attach to the main process instead of starting a new one.
  final bool attach;
}

class ConsoleScreen extends ConsumerStatefulWidget {
  const ConsoleScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<ConsoleScreen> createState() => _ConsoleScreenState();
}

enum _Phase { choosing, connecting, connected, closed }

class _ConsoleScreenState extends ConsumerState<ConsoleScreen> {
  final Terminal _terminal = Terminal(maxLines: 5000);
  final TerminalController _terminalController = TerminalController();
  final FocusNode _focus = FocusNode();

  _Phase _phase = _Phase.choosing;
  ConsoleOptions _options = const ConsoleOptions();
  ExecSocket? _socket;
  StreamSubscription<String>? _output;
  String? _execId;
  AppError? _error;
  bool _ctrlArmed = false;
  Timer? _resizeDebounce;
  (int, int)? _size;

  @override
  void initState() {
    super.initState();
    _terminal.onOutput = _send;
    _terminal.onResize = (width, height, _, __) {
      _size = (height, width);
      _resizeDebounce?.cancel();
      _resizeDebounce = Timer(const Duration(milliseconds: 250), _pushResize);
    };
  }

  @override
  void dispose() {
    _resizeDebounce?.cancel();
    _disconnect();
    _focus.dispose();
    _terminalController.dispose();
    super.dispose();
  }

  void _send(String data) {
    var out = data;
    if (_ctrlArmed && data.length == 1) {
      final code = data.toUpperCase().codeUnitAt(0);
      // Ctrl+@..Ctrl+_ map to 0x00..0x1F.
      if (code >= 0x40 && code <= 0x5F) out = String.fromCharCode(code - 0x40);
      setState(() => _ctrlArmed = false);
    }
    _socket?.send(out);
  }

  Future<void> _pushResize() async {
    final size = _size;
    if (size == null || _phase != _Phase.connected) return;
    try {
      final env = await requireEnvironmentFor(ref);
      if (_options.attach) {
        await env.docker
            .resizeContainerTty(widget.id, rows: size.$1, cols: size.$2);
      } else if (_execId != null) {
        await env.docker.resizeExec(_execId!, rows: size.$1, cols: size.$2);
      }
    } catch (_) {
      // Resizing is cosmetic; the shell keeps working at the old size.
    }
  }

  Future<void> _disconnect() async {
    await _output?.cancel();
    _output = null;
    await _socket?.close();
    _socket = null;
  }

  Future<void> _connect(ConsoleOptions options) async {
    setState(() {
      _options = options;
      _phase = _Phase.connecting;
      _error = null;
    });
    await _disconnect();
    try {
      final connection = await ref.read(activeConnectionProvider.future);
      if (connection == null) throw AppError.noServerSelected();
      final env = await requireEnvironmentFor(ref);
      final details =
          await ref.read(containerDetailsProvider(widget.id).future);

      // Each attempt needs a fresh exec: an exec instance can be used once.
      Future<ExecSocket> attempt() async {
        if (!options.attach) {
          _execId = await env.docker.createExec(
            details.id,
            command: options.command,
            user: options.user,
          );
        } else {
          _execId = null;
        }
        return ExecSocket.connect(
          ExecSocket.buildUri(
            connection.profile.baseUrl,
            environmentId: env.id,
            id: options.attach ? details.id : _execId!,
            attach: options.attach,
          ),
          headers: await connection.session.socketHeaders(),
          allowBadCertificate: connection.profile.allowBadCertificate,
        );
      }

      ExecSocket socket;
      try {
        socket = await attempt();
      } on AppError catch (error) {
        // An expired JWT only shows up as a refused upgrade: log in again once.
        if (!error.isAuthFailure ||
            connection.session.mode != AuthMode.password) {
          rethrow;
        }
        connection.session.invalidate();
        await connection.session.login();
        socket = await attempt();
      }
      if (!mounted) {
        await socket.close();
        return;
      }
      _socket = socket;
      _output = socket.output.listen(
        _terminal.write,
        onError: (Object error) {
          if (mounted) setState(() => _error = mapError(error));
        },
        onDone: () {
          if (!mounted) return;
          _terminal.write('\r\n\x1b[2m[session closed]\x1b[0m\r\n');
          setState(() => _phase = _Phase.closed);
        },
      );
      setState(() => _phase = _Phase.connected);
      _focus.requestFocus();
      _pushResize();
      if (options.attach) {
        // An attached shell shows nothing until it gets input.
        _socket?.send('\n');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.choosing;
        _error = mapError(error);
      });
    }
  }

  void _key(TerminalKey key) {
    _terminal.keyInput(key, ctrl: _ctrlArmed);
    if (_ctrlArmed) setState(() => _ctrlArmed = false);
    _focus.requestFocus();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) _terminal.paste(text);
  }

  @override
  Widget build(BuildContext context) {
    final name = ref.watch(containerDetailsProvider(widget.id)).value?.name;
    return Scaffold(
      appBar: AppBar(
        title: Text(name == null ? 'Console' : 'Console · $name'),
        actions: [
          if (_phase == _Phase.connected) ...[
            IconButton(
              tooltip: 'Paste',
              icon: const Icon(Icons.content_paste),
              onPressed: _paste,
            ),
            IconButton(
              tooltip: 'Disconnect',
              icon: const Icon(Icons.link_off),
              onPressed: () async {
                await _disconnect();
                if (mounted) setState(() => _phase = _Phase.closed);
              },
            ),
          ],
          if (_phase == _Phase.closed)
            IconButton(
              tooltip: 'Reconnect',
              icon: const Icon(Icons.refresh),
              onPressed: () => _connect(_options),
            ),
        ],
      ),
      body: SafeArea(
        child: switch (_phase) {
          _Phase.choosing => _Chooser(
              error: _error,
              initial: _options,
              onConnect: _connect,
            ),
          _Phase.connecting => const Center(child: CircularProgressIndicator()),
          _ => Column(
              children: [
                Expanded(
                  child: TerminalView(
                    _terminal,
                    controller: _terminalController,
                    focusNode: _focus,
                    autofocus: true,
                    readOnly: _phase != _Phase.connected,
                    theme: TerminalThemes.defaultTheme,
                    textStyle: const TerminalStyle(fontSize: 13),
                    padding: const EdgeInsets.all(4),
                  ),
                ),
                if (_phase == _Phase.connected) _keyBar(context),
              ],
            ),
        },
      ),
    );
  }

  Widget _keyBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget key(String label, VoidCallback onTap, {bool active = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Material(
            color: active ? scheme.primary : scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onTap,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text(
                  label,
                  style: TextStyle(
                    color: active ? scheme.onPrimary : scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        );
    return Container(
      color: scheme.surfaceContainer,
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            key('Esc', () => _key(TerminalKey.escape)),
            key('Tab', () => _key(TerminalKey.tab)),
            key('Ctrl', () => setState(() => _ctrlArmed = !_ctrlArmed),
                active: _ctrlArmed),
            key('^C', () => _socket?.send('\x03')),
            key('^D', () => _socket?.send('\x04')),
            key('←', () => _key(TerminalKey.arrowLeft)),
            key('↑', () => _key(TerminalKey.arrowUp)),
            key('↓', () => _key(TerminalKey.arrowDown)),
            key('→', () => _key(TerminalKey.arrowRight)),
            key('|', () => _send('|')),
            key('/', () => _send('/')),
            key('-', () => _send('-')),
            key('~', () => _send('~')),
          ],
        ),
      ),
    );
  }
}

class _Chooser extends StatefulWidget {
  const _Chooser({
    required this.initial,
    required this.onConnect,
    this.error,
  });

  final ConsoleOptions initial;
  final ValueChanged<ConsoleOptions> onConnect;
  final AppError? error;

  @override
  State<_Chooser> createState() => _ChooserState();
}

class _ChooserState extends State<_Chooser> {
  static const List<String> _shells = ['/bin/sh', '/bin/bash', '/bin/ash'];

  late String _shell;
  late final TextEditingController _custom;
  late final TextEditingController _user;
  bool _attach = false;

  @override
  void initState() {
    super.initState();
    final command = widget.initial.command.join(' ');
    _shell = _shells.contains(command) ? command : 'custom';
    _custom = TextEditingController(text: _shell == 'custom' ? command : '');
    _user = TextEditingController(text: widget.initial.user);
    _attach = widget.initial.attach;
  }

  @override
  void dispose() {
    _custom.dispose();
    _user.dispose();
    super.dispose();
  }

  void _submit() {
    final command = _shell == 'custom'
        ? _custom.text.trim().split(RegExp(r'\s+'))
        : [_shell];
    widget.onConnect(ConsoleOptions(
      command: command.where((part) => part.isNotEmpty).toList(),
      user: _user.text.trim(),
      attach: _attach,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (widget.error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: InlineError(message: widget.error!.message),
          ),
        SectionCard(
          title: 'Connect',
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('New shell (exec)')),
                ButtonSegment(value: true, label: Text('Attach')),
              ],
              selected: {_attach},
              onSelectionChanged: (value) =>
                  setState(() => _attach = value.first),
            ),
            const SizedBox(height: 12),
            if (!_attach) ...[
              LabeledDropdown<String>(
                label: 'Command',
                value: _shell,
                items: [
                  for (final shell in _shells)
                    DropdownMenuItem(value: shell, child: Text(shell)),
                  const DropdownMenuItem(
                      value: 'custom', child: Text('Custom…')),
                ],
                onChanged: (value) =>
                    setState(() => _shell = value ?? '/bin/sh'),
              ),
              if (_shell == 'custom')
                LabeledTextField(
                  label: 'Command',
                  controller: _custom,
                  monospace: true,
                  helperText: 'e.g. python3 or psql -U postgres',
                ),
              LabeledTextField(
                label: 'User (optional)',
                controller: _user,
                helperText: 'Name or UID, e.g. root or 1000',
              ),
            ] else
              const Text(
                'Attach connects to the container\'s main process. It only '
                'works for containers started with a TTY and stdin open. '
                'Ctrl+C will stop the main process.',
              ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _submit,
              icon: const Icon(Icons.terminal),
              label: const Text('Connect'),
            ),
          ],
        ),
      ],
    );
  }
}
