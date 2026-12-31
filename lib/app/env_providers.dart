import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/api/portainer_api.dart';
import '../data/models/models.dart';
import 'providers.dart';

final dashboardProvider = envData((ref, env) => env.docker.dashboard());

final dockerInfoProvider = envData((ref, env) => env.docker.info());

final diskUsageProvider = envData((ref, env) => env.docker.diskUsage());

final containersProvider = envData((ref, env) => env.docker.containers());

final imagesProvider = envData((ref, env) => env.docker.images());

final volumesProvider = envData((ref, env) => env.docker.volumes());

final networksProvider = envData((ref, env) => env.docker.networks());

final registriesProvider = serverData((ref, api) => api.registries());

/// Stacks of the active environment only.
final stacksProvider = envData((ref, env) async {
  final stacks = await env.api.stacks();
  return stacks
      .where((stack) => stack.endpointId == env.id)
      .toList(growable: false);
});

final containerDetailsProvider = FutureProvider.autoDispose
    .family<ContainerDetails, String>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.docker.inspectContainer(id);
});

final containerTopProvider = FutureProvider.autoDispose
    .family<(List<String>, List<List<String>>), String>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.docker.top(id);
});

final imageDetailsProvider =
    FutureProvider.autoDispose.family<ImageDetails, String>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.docker.inspectImage(id);
});

final networkDetailsProvider =
    FutureProvider.autoDispose.family<NetworkSummary, String>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.docker.inspectNetwork(id);
});

final stackDetailsProvider =
    FutureProvider.autoDispose.family<PortainerStack, int>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.api.stack(id);
});

final stackFileProvider =
    FutureProvider.autoDispose.family<String, int>((ref, id) async {
  final env = await requireEnvironment(ref);
  return env.api.stackFile(id);
});

/// A stack and its compose file as the server has them at one moment.
class StackSnapshot {
  const StackSnapshot(this.stack, this.composeFile);

  final PortainerStack stack;

  /// Empty for a Git stack: its file comes from the repository.
  final String composeFile;
}

Future<StackSnapshot> fetchStackSnapshot(PortainerApi api, int id) async {
  final stack = await api.stack(id);
  return StackSnapshot(stack, stack.isGit ? '' : await api.stackFile(id));
}

/// What the stack editor starts from. Only the editor watches it, so it is
/// fetched anew each time the editor opens, however long the stack page has
/// been showing an older copy. Left out of [refreshEnvironmentData]: the text
/// being edited must not change underneath.
final stackForEditingProvider =
    FutureProvider.autoDispose.family<StackSnapshot, int>((ref, id) async {
  final env = await requireEnvironment(ref);
  return fetchStackSnapshot(env.api, id);
});

/// Compose projects that have containers here but no Portainer stack:
/// created outside Portainer, so Portainer has "limited" control.
final externalStacksProvider = FutureProvider<List<ExternalStack>>((ref) async {
  final containers = await ref.watch(containersProvider.future);
  final stacks = await ref.watch(stacksProvider.future);
  final known = stacks.map((stack) => stack.name).toSet();
  final byProject = <String, List<ContainerSummary>>{};
  for (final container in containers) {
    final project = container.composeProject;
    if (project == null || known.contains(project)) continue;
    byProject.putIfAbsent(project, () => []).add(container);
  }
  final result = byProject.entries
      .map((entry) => ExternalStack(entry.key, entry.value))
      .toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  return result;
});

class ExternalStack {
  const ExternalStack(this.name, this.containers);

  final String name;
  final List<ContainerSummary> containers;

  int get running => containers.where((c) => c.isRunning).length;
}

/// Invalidates everything read from the active environment. Called after
/// any change and on pull-to-refresh.
void refreshEnvironmentData(WidgetRef ref) {
  ref.invalidate(dashboardProvider);
  ref.invalidate(dockerInfoProvider);
  ref.invalidate(diskUsageProvider);
  ref.invalidate(containersProvider);
  ref.invalidate(imagesProvider);
  ref.invalidate(volumesProvider);
  ref.invalidate(networksProvider);
  ref.invalidate(stacksProvider);
  ref.invalidate(containerDetailsProvider);
  ref.invalidate(containerTopProvider);
  ref.invalidate(imageDetailsProvider);
  ref.invalidate(networkDetailsProvider);
  ref.invalidate(stackDetailsProvider);
  ref.invalidate(stackFileProvider);
}
