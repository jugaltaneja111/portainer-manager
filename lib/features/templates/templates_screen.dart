import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/providers.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../stacks/stack_editor_screen.dart';

final appTemplatesProvider = serverData((ref, api) => api.appTemplates());

final customTemplatesProvider = serverData((ref, api) => api.customTemplates());

class TemplatesScreen extends ConsumerStatefulWidget {
  const TemplatesScreen({super.key});

  @override
  ConsumerState<TemplatesScreen> createState() => _TemplatesScreenState();
}

class _TemplatesScreenState extends ConsumerState<TemplatesScreen> {
  final TextEditingController _search = TextEditingController();
  String? _category;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _open(AppTemplate template) async {
    if (template.isContainer) {
      context.push('/containers/new', extra: template);
      return;
    }
    if (!template.isComposeStack) {
      showMessage(context, 'Swarm stack templates are not supported.');
      return;
    }
    await _loadAndOpen(
      () async {
        final api = (await ref.read(activeConnectionProvider.future))!.api;
        return api.appTemplateFile(template.id);
      },
      (file) => StackDraft(
        name: template.title
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
            .replaceAll(RegExp(r'^-+|-+$'), ''),
        composeFile: file,
        variables: template.env,
        note: template.note,
        fromAppTemplate: true,
      ),
    );
  }

  Future<void> _openCustom(CustomTemplate template) async {
    await _loadAndOpen(
      () async {
        final api = (await ref.read(activeConnectionProvider.future))!.api;
        return api.customTemplateFile(template.id);
      },
      (file) => StackDraft(
        name: template.title
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
            .replaceAll(RegExp(r'^-+|-+$'), ''),
        composeFile: file,
        variables: template.variables,
        note: template.note,
      ),
    );
  }

  Future<void> _loadAndOpen(
    Future<String> Function() load,
    StackDraft Function(String file) build,
  ) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(child: CircularProgressIndicator()),
    );
    try {
      final file = await load();
      if (!mounted) return;
      Navigator.of(context).pop();
      context.push('/stacks/new', extra: build(file));
    } catch (error) {
      if (!mounted) return;
      Navigator.of(context).pop();
      showErrorSnack(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('App templates'),
          bottom: const TabBar(
            tabs: [Tab(text: 'Templates'), Tab(text: 'Custom')],
          ),
        ),
        body: TabBarView(
          children: [_appTemplates(), _customTemplates()],
        ),
      ),
    );
  }

  Widget _appTemplates() {
    final templates = ref.watch(appTemplatesProvider);
    return AsyncView<List<AppTemplate>>(
      value: templates,
      onRetry: () => ref.invalidate(appTemplatesProvider),
      builder: (context, list) {
        final usable = list.where((t) => !t.isSwarmStack).toList();
        final categories = {
          for (final t in usable) ...t.categories,
        }.toList()
          ..sort();
        final needle = _search.text.trim().toLowerCase();
        final visible = usable.where((t) {
          if (_category != null && !t.categories.contains(_category)) {
            return false;
          }
          return needle.isEmpty ||
              t.title.toLowerCase().contains(needle) ||
              t.description.toLowerCase().contains(needle);
        }).toList()
          ..sort(
              (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search templates',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: const Text('All'),
                      selected: _category == null,
                      onSelected: (_) => setState(() => _category = null),
                    ),
                  ),
                  for (final category in categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(category),
                        selected: _category == category,
                        onSelected: (_) => setState(() => _category = category),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final t = visible[index];
                  return ListTile(
                    leading: _Logo(url: t.logo),
                    title: Text(t.title),
                    subtitle: Text(
                      '${t.typeLabel} · ${t.description}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _open(t),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _customTemplates() {
    final templates = ref.watch(customTemplatesProvider);
    return AsyncView<List<CustomTemplate>>(
      value: templates,
      onRetry: () => ref.invalidate(customTemplatesProvider),
      isEmpty: (list) => list.where((t) => t.isCompose).isEmpty,
      empty: const EmptyState(
        icon: Icons.apps_outlined,
        title: 'No custom templates',
        message: 'Save a compose file as a custom template in Portainer to '
            'deploy it again later.',
      ),
      builder: (context, list) => ListView(
        children: [
          for (final t in list.where((t) => t.isCompose))
            ListTile(
              leading: _Logo(url: t.logo),
              title: Text(t.title),
              subtitle: Text(t.description),
              onTap: () => _openCustom(t),
              trailing: IconButton(
                tooltip: 'Delete',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  final ok = await confirmAction(
                    context,
                    title: 'Delete "${t.title}"?',
                    message: 'Stacks deployed from it keep running.',
                    confirmLabel: 'Delete',
                    destructive: true,
                  );
                  if (!ok) return;
                  try {
                    final api =
                        (await ref.read(activeConnectionProvider.future))!.api;
                    await api.deleteCustomTemplate(t.id);
                    ref.invalidate(customTemplatesProvider);
                  } catch (error) {
                    if (context.mounted) showErrorSnack(context, error);
                  }
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    const fallback = CircleAvatar(child: Icon(Icons.apps));
    if (!url.startsWith('http')) return fallback;
    return SizedBox(
      width: 40,
      height: 40,
      child: Image.network(
        url,
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }
}
