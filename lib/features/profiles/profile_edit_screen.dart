import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../core/access_token.dart';
import '../../core/app_info.dart';
import '../../core/errors.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/form_fields.dart';

class ProfileEditScreen extends ConsumerStatefulWidget {
  const ProfileEditScreen({super.key, this.profile});

  final ServerProfile? profile;

  @override
  ConsumerState<ProfileEditScreen> createState() => _ProfileEditScreenState();
}

class _ProfileEditScreenState extends ConsumerState<ProfileEditScreen> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _username;
  late final TextEditingController _secret;

  final TextEditingController _accessId = TextEditingController();
  final TextEditingController _accessSecret = TextEditingController();

  AuthMode _mode = AuthMode.password;
  bool _allowBadCertificate = false;
  bool _obscureSecret = true;
  bool _useAccess = false;
  bool _saving = false;
  bool _testing = false;
  String? _error;
  ConnectionCheckResult? _testResult;
  String? _storedSecret;
  AccessServiceToken? _storedAccess;

  /// Saving waits for this, or it could drop a token not read yet.
  Future<void> _stored = Future.value();

  bool get _isNew => widget.profile == null;

  /// Switching the login method throws the stored secret away.
  bool get _modeChanged =>
      widget.profile != null && widget.profile!.authMode != _mode;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _name = TextEditingController(text: profile?.name ?? '');
    _baseUrl = TextEditingController(text: profile?.baseUrl ?? 'https://');
    _username = TextEditingController(text: profile?.username ?? 'admin');
    _secret = TextEditingController();
    _mode = profile?.authMode ?? AuthMode.password;
    _allowBadCertificate = profile?.allowBadCertificate ?? false;
    if (profile != null) _stored = _loadSecret(profile.id);
  }

  Future<void> _loadSecret(String id) async {
    final notifier = ref.read(profilesProvider.notifier);
    final secret = await notifier.secretFor(id);
    final access = await notifier.accessFor(id);
    if (!mounted) return;
    setState(() {
      _storedSecret = secret;
      _storedAccess = access;
      if (access != null) {
        _useAccess = true;
        _accessId.text = access.clientId;
      }
    });
  }

  Future<bool> _loaded() async {
    try {
      await _stored;
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'The saved login could not be read: $error');
      }
      return false;
    }
    return mounted;
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _username.dispose();
    _secret.dispose();
    _accessId.dispose();
    _accessSecret.dispose();
    super.dispose();
  }

  ServerProfile _buildProfile() {
    final existing = widget.profile;
    return ServerProfile(
      id: existing?.id ?? ServerProfile.newId(),
      name: _name.text.trim(),
      baseUrl: normalizeBaseUrl(_baseUrl.text),
      authMode: _mode,
      username: _mode == AuthMode.password ? _username.text.trim() : '',
      allowBadCertificate: _allowBadCertificate,
      lastConnectedAt: existing?.lastConnectedAt,
      lastVersion: existing?.lastVersion,
    );
  }

  String get _effectiveSecret => _secret.text.isNotEmpty || _modeChanged
      ? _secret.text
      : (_storedSecret ?? '');

  /// The Cloudflare Access token as the form has it; null when it is off.
  AccessServiceToken? get _access {
    if (!_useAccess) return null;
    final secret = AccessServiceToken.clean(_accessSecret.text);
    return AccessServiceToken(
      clientId: AccessServiceToken.clean(_accessId.text),
      clientSecret:
          secret.isEmpty ? (_storedAccess?.clientSecret ?? '') : secret,
    );
  }

  String? _validateAccess() {
    final access = _access;
    if (access == null) return null;
    if (!normalizeBaseUrl(_baseUrl.text).startsWith('https://')) {
      return 'Cloudflare Access needs an https:// address, or the service '
          'token would travel unencrypted.';
    }
    if (access.clientId.isEmpty) {
      return 'Enter the client ID of the Cloudflare Access service token.';
    }
    if (access.clientSecret.isEmpty) {
      return 'Enter the client secret of the Cloudflare Access service token.';
    }
    if (!AccessServiceToken.isUsable(access.clientId) ||
        !AccessServiceToken.isUsable(access.clientSecret)) {
      return 'The Cloudflare Access client ID and secret can\'t contain spaces '
          'or line breaks. Copy them again.';
    }
    return null;
  }

  String? _validate() {
    if (_name.text.trim().isEmpty) return 'Give this server a name.';
    if (normalizeBaseUrl(_baseUrl.text).isEmpty) {
      return 'Enter a valid address, for example https://192.168.1.10:9443';
    }
    if (_mode == AuthMode.password && _username.text.trim().isEmpty) {
      return 'Enter your Portainer user name.';
    }
    if ((_isNew || _modeChanged) && _secret.text.isEmpty) {
      return _mode == AuthMode.password
          ? 'Enter your Portainer password.'
          : 'Paste an access token (it starts with ptr_).';
    }
    return _validateAccess();
  }

  Future<void> _test() async {
    if (!await _loaded()) return;
    final validation = _validate();
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _testResult = null;
    });
    try {
      final result = await ref
          .read(profilesProvider.notifier)
          .test(_buildProfile(), secret: _effectiveSecret, access: _access);
      if (!mounted) return;
      setState(() => _testResult = result);
      final existing = widget.profile;
      if (existing != null) {
        await ref
            .read(profilesProvider.notifier)
            .markConnected(existing.id, result.version);
      }
    } catch (error) {
      if (!mounted) return;
      setState(
          () => _error = error is AppError ? error.message : error.toString());
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _save() async {
    if (!await _loaded()) return;
    final validation = _validate();
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final profile = _buildProfile();
    final notifier = ref.read(profilesProvider.notifier);
    final secret = _secret.text.isEmpty ? null : _secret.text;
    final isFirstServer = ref.read(profilesProvider).isEmpty;
    try {
      if (_isNew) {
        await notifier.add(profile, secret ?? '', access: _access);
        if (ref.read(settingsProvider).activeProfileId == null) {
          await ref
              .read(settingsProvider.notifier)
              .setActiveProfile(profile.id);
        }
      } else {
        await notifier.setAccess(profile.id, _access);
        await notifier.update(profile, secret: secret);
        // New credentials or address: reconnect.
        ref.invalidate(activeConnectionProvider);
      }
      if (!mounted) return;
      showMessage(context, 'Server saved.');
      if (isFirstServer) {
        context.go('/');
      } else {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is AppError ? error.message : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final password = _mode == AuthMode.password;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'Add server' : 'Edit server'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text('Save'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          SectionCard(
            title: 'Server',
            children: [
              LabeledTextField(
                label: 'Name',
                controller: _name,
                helperText: 'Only used inside $kAppName.',
              ),
              LabeledTextField(
                label: 'Address',
                controller: _baseUrl,
                keyboardType: TextInputType.url,
                helperText:
                    'Portainer URL with scheme and port, e.g. https://192.168.1.10:9443, '
                    'http://100.64.0.4:9000 or https://portainer.example.com',
              ),
              LabeledSwitch(
                title: 'Trust self-signed certificate',
                subtitle: 'Portainer\'s default HTTPS certificate on :9443 is '
                    'self-signed. Only enable this for your own server.',
                value: _allowBadCertificate,
                onChanged: (value) =>
                    setState(() => _allowBadCertificate = value),
              ),
            ],
          ),
          SectionCard(
            title: 'Login',
            children: [
              SegmentedButton<AuthMode>(
                segments: const [
                  ButtonSegment(
                    value: AuthMode.password,
                    icon: Icon(Icons.password),
                    label: Text('Username'),
                  ),
                  ButtonSegment(
                    value: AuthMode.token,
                    icon: Icon(Icons.key_outlined),
                    label: Text('Access token'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (value) => setState(() {
                  _mode = value.first;
                  _secret.clear();
                  _testResult = null;
                }),
              ),
              const SizedBox(height: 8),
              if (password)
                LabeledTextField(
                  label: 'User name',
                  controller: _username,
                  autofillHints: const [AutofillHints.username],
                ),
              LabeledTextField(
                label: password
                    ? (_isNew || _modeChanged
                        ? 'Password'
                        : 'New password (optional)')
                    : (_isNew || _modeChanged
                        ? 'Access token'
                        : 'New access token (optional)'),
                controller: _secret,
                obscureText: _obscureSecret,
                autofillHints: password ? const [AutofillHints.password] : null,
                helperText: password
                    ? 'The app signs in and renews the session itself.'
                    : 'Create one in Portainer under My account → Access tokens.',
                suffix: IconButton(
                  onPressed: () =>
                      setState(() => _obscureSecret = !_obscureSecret),
                  icon: Icon(
                    _obscureSecret
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
            ],
          ),
          SectionCard(
            title: 'Cloudflare Access',
            children: [
              LabeledSwitch(
                title: 'Use a service token',
                subtitle: 'Only for an address behind a Cloudflare Access '
                    'login.',
                value: _useAccess,
                onChanged: (value) => setState(() {
                  _useAccess = value;
                  _testResult = null;
                }),
              ),
              if (_useAccess) ...[
                LabeledTextField(
                  label: 'Client ID',
                  controller: _accessId,
                  helperText: 'Ends in .access',
                ),
                LabeledTextField(
                  label: _storedAccess == null
                      ? 'Client secret'
                      : 'New client secret (optional)',
                  controller: _accessSecret,
                  obscureText: true,
                  helperText: 'The application in Cloudflare also needs a '
                      'policy with the action Service Auth for this token.',
                ),
              ],
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(message: _error!),
            ),
          if (_testResult != null)
            SectionCard(
              title: 'Connection OK',
              children: [
                InfoRow(
                  label: 'Portainer',
                  value: '${_testResult!.version} ${_testResult!.edition}',
                ),
                InfoRow(
                  label: 'Signed in as',
                  value: '${_testResult!.username}'
                      '${_testResult!.isAdmin ? ' (administrator)' : ''}',
                ),
                InfoRow(
                  label: 'Environments',
                  value: '${_testResult!.environmentCount}',
                ),
                InfoRow(
                  label: 'Response time',
                  value: '${_testResult!.responseTime?.inMilliseconds ?? 0} ms',
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _testing ? null : _test,
                    icon: _testing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering),
                    label: const Text('Test connection'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Save'),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Text(
              'The password or token, and the Cloudflare Access service token, '
              'are kept in the iOS keychain or Android encrypted storage and '
              'never written to logs.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
