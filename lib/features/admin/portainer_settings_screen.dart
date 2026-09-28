import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';

final portainerSettingsProvider = serverData((ref, api) => api.settings());

class PortainerSettingsScreen extends ConsumerWidget {
  const PortainerSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(portainerSettingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Portainer settings')),
      body: AsyncView<Map<String, dynamic>>(
        value: settings,
        onRetry: () => ref.invalidate(portainerSettingsProvider),
        builder: (context, data) => _SettingsForm(initial: data),
      ),
    );
  }
}

class _SettingsForm extends ConsumerStatefulWidget {
  const _SettingsForm({required this.initial});

  final Map<String, dynamic> initial;

  @override
  ConsumerState<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends ConsumerState<_SettingsForm> {
  static const List<String> _snapshotOptions = ['1m', '5m', '15m', '30m', '1h'];
  static const List<String> _sessionOptions = [
    '1h',
    '4h',
    '8h',
    '24h',
    '168h',
    '720h',
    '8760h',
  ];

  late String _snapshot;
  late String _session;
  late final TextEditingController _templates;
  late final TextEditingController _logo;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final data = widget.initial;
    _snapshot = asString(data['SnapshotInterval'], '5m');
    _session = asString(data['UserSessionTimeout'], '8h');
    _templates = TextEditingController(text: asString(data['TemplatesURL']));
    _logo = TextEditingController(text: asString(data['LogoURL']));
  }

  @override
  void dispose() {
    _templates.dispose();
    _logo.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final api = (await ref.read(activeConnectionProvider.future))!.api;
      await api.updateSettings({
        'SnapshotInterval': _snapshot,
        'UserSessionTimeout': _session,
        'TemplatesURL': _templates.text.trim(),
        'LogoURL': _logo.text.trim(),
      });
      ref.invalidate(portainerSettingsProvider);
      if (mounted) showMessage(context, 'Settings saved.');
    } catch (error) {
      if (mounted) showErrorSnack(context, error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = asInt(widget.initial['AuthenticationMethod'], 1);
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        SectionCard(
          title: 'General',
          children: [
            LabeledDropdown<String>(
              label: 'Snapshot interval',
              value: _snapshotOptions.contains(_snapshot) ? _snapshot : null,
              helperText: 'How often Portainer records environment counts.',
              items: [
                for (final option in {..._snapshotOptions, _snapshot})
                  DropdownMenuItem(value: option, child: Text(option)),
              ],
              onChanged: (value) => setState(() => _snapshot = value ?? '5m'),
            ),
            LabeledDropdown<String>(
              label: 'Session lifetime',
              value: _session,
              helperText: 'How long a login lasts. The app logs in again by '
                  'itself when it expires.',
              items: [
                for (final option in {..._sessionOptions, _session})
                  DropdownMenuItem(value: option, child: Text(option)),
              ],
              onChanged: (value) => setState(() => _session = value ?? '8h'),
            ),
            LabeledTextField(
              label: 'App templates URL',
              controller: _templates,
              helperText: 'Empty uses Portainer\'s default template list.',
            ),
            LabeledTextField(label: 'Logo URL', controller: _logo),
          ],
        ),
        SectionCard(
          title: 'Authentication',
          children: [
            InfoRow(
              label: 'Method',
              value: switch (auth) {
                2 => 'LDAP',
                3 => 'OAuth',
                _ => 'Internal',
              },
            ),
            const Text('LDAP and OAuth are configured in the web UI.'),
          ],
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Save'),
          ),
        ),
      ],
    );
  }
}

class BackupScreen extends ConsumerStatefulWidget {
  const BackupScreen({super.key});

  @override
  ConsumerState<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends ConsumerState<BackupScreen> {
  final TextEditingController _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _backup() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = (await ref.read(activeConnectionProvider.future))!.api;
      final bytes = await api.backup(password: _password.text);
      final stamp = formatDateTime(DateTime.now())
          .replaceAll(RegExp(r'[^0-9]'), '')
          .substring(0, 12);
      final name = 'portainer-backup_$stamp.tar.gz';
      await SharePlus.instance.share(ShareParams(
        files: [
          XFile.fromData(bytes, mimeType: 'application/gzip', name: name)
        ],
        fileNameOverrides: [name],
        subject: 'Portainer backup',
      ));
      if (mounted) {
        showMessage(context, 'Backup of ${formatBytes(bytes.length)} ready.');
      }
    } catch (error) {
      if (mounted) setState(() => _error = mapError(error).message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Backup')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(message: _error!),
            ),
          SectionCard(
            title: 'Back up Portainer',
            subtitle: 'Settings, users, environments and stack files. Not your '
                'containers\' data.',
            children: [
              LabeledTextField(
                label: 'Encryption password (optional)',
                controller: _password,
                obscureText: true,
                helperText: 'Needed again to restore the backup.',
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy ? null : _backup,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.backup_outlined),
                label: const Text('Create and share backup'),
              ),
              const SizedBox(height: 8),
              const Text('Restore a backup from the Portainer web UI during '
                  'a fresh install.'),
            ],
          ),
        ],
      ),
    );
  }
}
