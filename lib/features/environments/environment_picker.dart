import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../core/state_tone.dart';
import '../../data/models/models.dart';
import '../../widgets/state_chip.dart';

/// App bar title with the active environment underneath; tap to switch.
class EnvironmentTitle extends ConsumerWidget {
  const EnvironmentTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final env = ref.watch(activeEnvironmentProvider).value;
    final profile = ref.watch(activeProfileProvider);
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => showEnvironmentPicker(context, ref),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (env != null) ...[
                  StateDot(
                    tone: env.isUp ? StateTone.good : StateTone.bad,
                    size: 8,
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    [profile?.name, env?.name].whereType<String>().join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                const Icon(Icons.arrow_drop_down, size: 18),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showEnvironmentPicker(BuildContext context, WidgetRef ref) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const _PickerSheet(),
  );
}

class _PickerSheet extends ConsumerWidget {
  const _PickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profiles = ref.watch(profilesProvider);
    final profile = ref.watch(activeProfileProvider);
    final environments = ref.watch(environmentsProvider);
    final active = ref.watch(activeEnvironmentProvider).value;
    final theme = Theme.of(context);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          children: [
            if (profiles.length > 1) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Server', style: theme.textTheme.titleSmall),
              ),
              for (final item in profiles)
                ListTile(
                  leading: Icon(
                    item.id == profile?.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: Text(item.name),
                  subtitle: Text(item.subtitle),
                  onTap: () async {
                    await ref
                        .read(settingsProvider.notifier)
                        .setActiveProfile(item.id);
                  },
                ),
              const Divider(),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Environment', style: theme.textTheme.titleSmall),
            ),
            ...environments.when(
              loading: () => const [
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [
                ListTile(
                  leading: const Icon(Icons.error_outline),
                  title: const Text('Could not load environments'),
                  subtitle: Text(error.toString()),
                ),
              ],
              data: (list) => [
                if (list.isEmpty)
                  const ListTile(
                    title: Text('This Portainer has no environments yet.'),
                  ),
                for (final env in list)
                  EnvironmentTile(
                    environment: env,
                    selected: env.id == active?.id,
                    onTap: env.isSupported && profile != null
                        ? () async {
                            await ref
                                .read(settingsProvider.notifier)
                                .setActiveEnvironment(profile.id, env.id);
                            if (context.mounted) Navigator.of(context).pop();
                          }
                        : null,
                  ),
              ],
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text('Manage servers'),
              onTap: () {
                Navigator.of(context).pop();
                context.push('/profiles');
              },
            ),
            ListTile(
              leading: const Icon(Icons.hub_outlined),
              title: const Text('Environment details'),
              onTap: () {
                Navigator.of(context).pop();
                context.push('/environments');
              },
            ),
          ],
        ),
      ),
    );
  }
}

class EnvironmentTile extends StatelessWidget {
  const EnvironmentTile({
    super.key,
    required this.environment,
    this.selected = false,
    this.onTap,
    this.trailing,
  });

  final Environment environment;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final env = environment;
    final snapshot = env.snapshot;
    final reason = env.unsupportedReason;
    final details = <String>[
      env.typeLabel,
      if (snapshot != null && snapshot.dockerVersion.isNotEmpty)
        'Docker ${snapshot.dockerVersion}',
      if (snapshot != null)
        '${snapshot.running} running / ${snapshot.stopped} stopped',
    ];
    return ListTile(
      enabled: onTap != null || reason == null,
      leading: Icon(
        selected ? Icons.check_circle : Icons.dns_outlined,
        color: selected ? Theme.of(context).colorScheme.primary : null,
      ),
      title: Row(
        children: [
          Flexible(child: Text(env.name, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 8),
          StateChip(
            label: env.isUp ? 'up' : 'down',
            tone: env.isUp ? StateTone.good : StateTone.bad,
          ),
        ],
      ),
      subtitle: Text(reason ?? details.join(' · ')),
      trailing: trailing,
      onTap: onTap,
    );
  }
}
