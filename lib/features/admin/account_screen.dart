import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/formatters.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';

final myApiKeysProvider = FutureProvider<List<ApiKey>>((ref) async {
  final connection = await requireConnection(ref);
  final me = await ref.watch(meProvider.future);
  return connection.api.apiKeys(me.id);
});

class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});

  Future<void> _changePassword(
    BuildContext context,
    WidgetRef ref,
    PortainerUser me,
  ) async {
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (context) => const _PasswordDialog(),
    );
    if (result == null || !context.mounted) return;
    try {
      final connection = (await ref.read(activeConnectionProvider.future))!;
      await connection.api
          .changeOwnPassword(me.id, current: result.$1, next: result.$2);
      final profile = connection.profile;
      // Keep the saved login working when the app signs in with this user.
      if (profile.authMode == AuthMode.password &&
          profile.username == me.username) {
        await ref
            .read(profilesProvider.notifier)
            .update(profile, secret: result.$2);
        ref.invalidate(activeConnectionProvider);
      }
      if (context.mounted) showMessage(context, 'Password changed.');
    } catch (error) {
      if (context.mounted) showErrorSnack(context, error);
    }
  }

  Future<void> _createToken(
    BuildContext context,
    WidgetRef ref,
    PortainerUser me,
  ) async {
    final description = await promptText(
      context,
      title: 'New access token',
      label: 'Description',
      helperText: 'e.g. "iPhone" or "CI"',
    );
    if (description == null || !context.mounted) return;
    final password = await promptText(
      context,
      title: 'Confirm with your password',
      label: 'Password',
      obscure: true,
    );
    if (password == null || !context.mounted) return;
    try {
      final api = (await ref.read(activeConnectionProvider.future))!.api;
      final key = await api.createApiKey(
        me.id,
        description: description,
        password: password,
      );
      ref.invalidate(myApiKeysProvider);
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Token created'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Copy it now; Portainer will not show it again.'),
              const SizedBox(height: 12),
              SelectableText(key,
                  style: const TextStyle(fontFamily: 'monospace')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: key));
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Copy and close'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (context.mounted) showErrorSnack(context, error);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final me = ref.watch(meProvider);
    final keys = ref.watch(myApiKeysProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('My account')),
      body: AsyncView<PortainerUser>(
        value: me,
        onRetry: () => ref.invalidate(meProvider),
        builder: (context, user) => ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            SectionCard(
              title: user.username,
              subtitle: user.roleLabel,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => _changePassword(context, ref, user),
                    icon: const Icon(Icons.password),
                    label: const Text('Change password'),
                  ),
                ),
              ],
            ),
            SectionCard(
              title: 'Access tokens',
              subtitle: 'For scripts, CI, or signing in this app without a '
                  'password.',
              trailing: IconButton(
                tooltip: 'New token',
                icon: const Icon(Icons.add),
                onPressed: () => _createToken(context, ref, user),
              ),
              children: [
                keys.when(
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => Text(error.toString()),
                  data: (list) => Column(
                    children: [
                      if (list.isEmpty) const Text('No tokens.'),
                      for (final key in list)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(key.description),
                          subtitle: Text(
                            '${key.prefix}… · created ${formatRelative(key.created)}'
                            ' · last used ${formatRelative(key.lastUsed)}',
                          ),
                          trailing: IconButton(
                            tooltip: 'Revoke',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () async {
                              final ok = await confirmAction(
                                context,
                                title: 'Revoke "${key.description}"?',
                                message: 'Anything using this token loses '
                                    'access immediately.',
                                confirmLabel: 'Revoke',
                                destructive: true,
                              );
                              if (!ok) return;
                              try {
                                final api = (await ref
                                        .read(activeConnectionProvider.future))!
                                    .api;
                                await api.deleteApiKey(user.id, key.id);
                                ref.invalidate(myApiKeysProvider);
                              } catch (error) {
                                if (context.mounted) {
                                  showErrorSnack(context, error);
                                }
                              }
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final TextEditingController _current = TextEditingController();
  final TextEditingController _next = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Change password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) InlineError(message: _error!),
          LabeledTextField(
            label: 'Current password',
            controller: _current,
            obscureText: true,
          ),
          LabeledTextField(
            label: 'New password',
            controller: _next,
            obscureText: true,
            helperText: 'At least 12 characters',
          ),
          LabeledTextField(
            label: 'Repeat new password',
            controller: _confirm,
            obscureText: true,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (_next.text.length < 12) {
              setState(() => _error = 'Use at least 12 characters.');
            } else if (_next.text != _confirm.text) {
              setState(() => _error = 'The new passwords differ.');
            } else {
              Navigator.of(context).pop((_current.text, _next.text));
            }
          },
          child: const Text('Change'),
        ),
      ],
    );
  }
}
