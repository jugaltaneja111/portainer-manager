import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../core/app_info.dart';
import '../../widgets/form_fields.dart';

class AboutScreen extends ConsumerWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(systemVersionProvider).value;
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          SectionCard(
            title: kAppName,
            subtitle: 'A mobile client for Portainer CE',
            children: [
              const InfoRow(label: 'App version', value: kAppVersion),
              const InfoRow(label: 'App ID', value: kApplicationId),
              if (version != null)
                InfoRow(
                  label: 'Server',
                  value:
                      'Portainer ${version.serverVersion} ${version.edition}',
                ),
            ],
          ),
          SectionCard(
            title: 'Scope',
            children: const [
              Text(
                'Manages standalone Docker environments: containers, stacks, '
                'images, volumes, networks, templates, registries, users and '
                'settings. Swarm, Kubernetes and Business Edition features are '
                'not supported. Not affiliated with Portainer.io.',
              ),
            ],
          ),
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: const Text('Portainer API documentation'),
            onTap: () => launchUrl(Uri.parse(kPortainerDocsUrl)),
          ),
          ListTile(
            leading: const Icon(Icons.code),
            title: const Text('Portainer on GitHub'),
            onTap: () => launchUrl(Uri.parse(kPortainerProjectUrl)),
          ),
        ],
      ),
    );
  }
}
