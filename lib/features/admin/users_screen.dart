import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/api/portainer_api.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/form_fields.dart';

final usersProvider = serverData((ref, api) => api.users());

final teamsProvider = serverData((ref, api) => api.teams());

final teamMembershipsProvider = FutureProvider.autoDispose
    .family<List<TeamMembership>, int>((ref, teamId) async {
  final connection = await requireConnection(ref);
  return connection.api.teamMemberships(teamId);
});

Future<void> _apiCall(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function(PortainerApi api) action, {
  String? success,
}) async {
  try {
    final api = (await ref.read(activeConnectionProvider.future))!.api;
    await action(api);
    if (success != null && context.mounted) showMessage(context, success);
  } catch (error) {
    if (context.mounted) showErrorSnack(context, error);
  }
}

class UsersScreen extends ConsumerWidget {
  const UsersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Users & teams'),
          bottom: const TabBar(tabs: [Tab(text: 'Users'), Tab(text: 'Teams')]),
        ),
        body: const TabBarView(children: [_UsersTab(), _TeamsTab()]),
      ),
    );
  }
}

class _UsersTab extends ConsumerWidget {
  const _UsersTab();

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<(String, String, bool)>(
      context: context,
      builder: (context) => const _NewUserDialog(),
    );
    if (result == null || !context.mounted) return;
    await _apiCall(
      context,
      ref,
      (api) => api.createUser(
        username: result.$1,
        password: result.$2,
        admin: result.$3,
      ),
      success: 'User ${result.$1} created.',
    );
    ref.invalidate(usersProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final users = ref.watch(usersProvider);
    final me = ref.watch(meProvider).value;
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        tooltip: 'New user',
        onPressed: () => _create(context, ref),
        child: const Icon(Icons.person_add_alt),
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(usersProvider),
        child: AsyncView<List<PortainerUser>>(
          value: users,
          onRetry: () => ref.invalidate(usersProvider),
          builder: (context, list) => ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              for (final user in list)
                ListTile(
                  leading: Icon(
                    user.isAdmin
                        ? Icons.admin_panel_settings
                        : Icons.person_outline,
                  ),
                  title: Text(user.username),
                  subtitle: Text(
                    user.roleLabel + (user.id == me?.id ? ' · you' : ''),
                  ),
                  trailing: user.id == me?.id
                      ? null
                      : PopupMenuButton<String>(
                          onSelected: (value) async {
                            switch (value) {
                              case 'role':
                                await _apiCall(
                                  context,
                                  ref,
                                  (api) => api.updateUserRole(
                                    user.id,
                                    admin: !user.isAdmin,
                                  ),
                                  success: 'Role changed.',
                                );
                                ref.invalidate(usersProvider);
                              case 'password':
                                final password = await promptText(
                                  context,
                                  title: 'New password for ${user.username}',
                                  label: 'Password',
                                  helperText: 'At least 12 characters',
                                  obscure: true,
                                );
                                if (password == null || !context.mounted) {
                                  return;
                                }
                                await _apiCall(
                                  context,
                                  ref,
                                  (api) =>
                                      api.resetUserPassword(user.id, password),
                                  success: 'Password reset.',
                                );
                              case 'delete':
                                final ok = await confirmAction(
                                  context,
                                  title: 'Delete ${user.username}?',
                                  message: 'Their access tokens stop working.',
                                  confirmLabel: 'Delete',
                                  destructive: true,
                                );
                                if (!ok || !context.mounted) return;
                                await _apiCall(
                                  context,
                                  ref,
                                  (api) => api.deleteUser(user.id),
                                  success: 'User deleted.',
                                );
                                ref.invalidate(usersProvider);
                            }
                          },
                          itemBuilder: (context) => [
                            PopupMenuItem(
                              value: 'role',
                              child: Text(user.isAdmin
                                  ? 'Make standard user'
                                  : 'Make administrator'),
                            ),
                            const PopupMenuItem(
                              value: 'password',
                              child: Text('Reset password'),
                            ),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('Delete'),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NewUserDialog extends StatefulWidget {
  const _NewUserDialog();

  @override
  State<_NewUserDialog> createState() => _NewUserDialogState();
}

class _NewUserDialogState extends State<_NewUserDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _password = TextEditingController();
  bool _admin = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New user'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_error != null) InlineError(message: _error!),
          LabeledTextField(label: 'Username', controller: _name),
          LabeledTextField(
            label: 'Password',
            controller: _password,
            obscureText: true,
            helperText: 'At least 12 characters',
          ),
          LabeledSwitch(
            title: 'Administrator',
            value: _admin,
            onChanged: (value) => setState(() => _admin = value),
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
            if (_name.text.trim().isEmpty) {
              setState(() => _error = 'Enter a username.');
            } else if (_password.text.length < 12) {
              setState(() => _error = 'Use at least 12 characters.');
            } else {
              Navigator.of(context)
                  .pop((_name.text.trim(), _password.text, _admin));
            }
          },
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class _TeamsTab extends ConsumerWidget {
  const _TeamsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final teams = ref.watch(teamsProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        tooltip: 'New team',
        onPressed: () async {
          final name =
              await promptText(context, title: 'New team', label: 'Name');
          if (name == null || !context.mounted) return;
          await _apiCall(context, ref, (api) => api.createTeam(name),
              success: 'Team created.');
          ref.invalidate(teamsProvider);
        },
        child: const Icon(Icons.group_add_outlined),
      ),
      body: RefreshIndicator(
        onRefresh: () async => ref.invalidate(teamsProvider),
        child: AsyncView<List<Team>>(
          value: teams,
          onRetry: () => ref.invalidate(teamsProvider),
          isEmpty: (list) => list.isEmpty,
          empty:
              const EmptyState(icon: Icons.groups_outlined, title: 'No teams'),
          builder: (context, list) => ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [for (final team in list) _TeamTile(team: team)],
          ),
        ),
      ),
    );
  }
}

class _TeamTile extends ConsumerWidget {
  const _TeamTile({required this.team});

  final Team team;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final users = ref.watch(usersProvider).value ?? const [];
    return ExpansionTile(
      leading: const Icon(Icons.groups_outlined),
      title: Text(team.name),
      children: [
        Consumer(
          builder: (context, ref, _) {
            final memberships = ref.watch(teamMembershipsProvider(team.id));
            return memberships.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) => Text(error.toString()),
              data: (list) {
                String nameOf(int id) =>
                    users.where((u) => u.id == id).firstOrNull?.username ??
                    '#$id';
                final memberIds = list.map((m) => m.userId).toSet();
                return Column(
                  children: [
                    for (final membership in list)
                      ListTile(
                        dense: true,
                        title: Text(nameOf(membership.userId)),
                        subtitle:
                            Text(membership.isLeader ? 'Leader' : 'Member'),
                        trailing: IconButton(
                          tooltip: 'Remove from team',
                          icon: const Icon(Icons.person_remove_outlined),
                          onPressed: () async {
                            await _apiCall(
                              context,
                              ref,
                              (api) => api.removeTeamMembership(membership.id),
                            );
                            ref.invalidate(teamMembershipsProvider(team.id));
                          },
                        ),
                      ),
                    OverflowBar(
                      children: [
                        TextButton.icon(
                          icon: const Icon(Icons.person_add_alt),
                          label: const Text('Add member'),
                          onPressed: () async {
                            final candidates = users
                                .where((u) => !memberIds.contains(u.id))
                                .toList();
                            final picked = await showDialog<PortainerUser>(
                              context: context,
                              builder: (context) => SimpleDialog(
                                title: Text('Add to ${team.name}'),
                                children: [
                                  for (final user in candidates)
                                    SimpleDialogOption(
                                      onPressed: () =>
                                          Navigator.of(context).pop(user),
                                      child: Text(user.username),
                                    ),
                                ],
                              ),
                            );
                            if (picked == null || !context.mounted) return;
                            await _apiCall(
                              context,
                              ref,
                              (api) => api.addTeamMember(team.id, picked.id),
                            );
                            ref.invalidate(teamMembershipsProvider(team.id));
                          },
                        ),
                        TextButton.icon(
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('Delete team'),
                          onPressed: () async {
                            final ok = await confirmAction(
                              context,
                              title: 'Delete ${team.name}?',
                              message: 'Members keep their accounts.',
                              confirmLabel: 'Delete',
                              destructive: true,
                            );
                            if (!ok || !context.mounted) return;
                            await _apiCall(
                                context, ref, (api) => api.deleteTeam(team.id));
                            ref.invalidate(teamsProvider);
                          },
                        ),
                      ],
                    ),
                  ],
                );
              },
            );
          },
        ),
      ],
    );
  }
}
