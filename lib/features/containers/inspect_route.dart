import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/env_providers.dart';
import '../../widgets/async_view.dart';
import '../common/json_view_screen.dart';

class ContainerInspectRoute extends ConsumerWidget {
  const ContainerInspectRoute({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final details = ref.watch(containerDetailsProvider(id));
    return details.maybeWhen(
      data: (c) => JsonViewScreen(title: 'Inspect · ${c.name}', json: c.raw),
      orElse: () => Scaffold(
        appBar: AppBar(title: const Text('Inspect')),
        body: AsyncView(
          value: details,
          onRetry: () => ref.invalidate(containerDetailsProvider(id)),
          builder: (context, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}
