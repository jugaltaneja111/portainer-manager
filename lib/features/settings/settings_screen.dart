import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/settings.dart';
import '../../widgets/form_fields.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text('App settings')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          SectionCard(
            title: 'Appearance',
            children: [
              SegmentedButton<AppThemeSetting>(
                segments: [
                  for (final theme in AppThemeSetting.values)
                    ButtonSegment(value: theme, label: Text(theme.label)),
                ],
                selected: {settings.theme},
                onSelectionChanged: (value) => controller.setTheme(value.first),
              ),
            ],
          ),
          SectionCard(
            title: 'Refresh',
            subtitle: 'How often visible lists and the dashboard reload.',
            children: [
              LabeledDropdown<Duration>(
                label: 'Auto refresh',
                value: settings.autoRefresh,
                items: [
                  for (final option in kRefreshOptions)
                    DropdownMenuItem(
                      value: option,
                      child: Text(describeInterval(option)),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) controller.setAutoRefresh(value);
                },
              ),
            ],
          ),
          SectionCard(
            title: 'Logs',
            children: [
              LabeledDropdown<int>(
                label: 'Lines to load',
                value: settings.logTail,
                items: [
                  for (final option in kLogTailOptions)
                    DropdownMenuItem(value: option, child: Text('$option')),
                ],
                onChanged: (value) {
                  if (value != null) controller.setLogTail(value);
                },
              ),
              LabeledSwitch(
                title: 'Show timestamps',
                value: settings.logTimestamps,
                onChanged: controller.setLogTimestamps,
              ),
            ],
          ),
          SectionCard(
            title: 'Alerts',
            children: [
              LabeledSwitch(
                title: 'In-app health alerts',
                subtitle: 'Checks every minute while the app is open and shows '
                    'a banner when a container becomes unhealthy or an '
                    'environment goes down.',
                value: settings.healthAlerts,
                onChanged: controller.setHealthAlerts,
              ),
              LabeledSwitch(
                title: 'Check for image updates',
                subtitle: 'Asks each image\'s registry (through the server) '
                    'whether its tag has a newer image, and shows an Update '
                    'button on containers that are behind. Rechecked every '
                    '30 minutes.',
                value: settings.imageUpdateChecks,
                onChanged: controller.setImageUpdateChecks,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
