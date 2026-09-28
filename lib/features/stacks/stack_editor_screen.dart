import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/async_view.dart';
import '../../widgets/code_editor.dart';
import '../../widgets/form_fields.dart';

/// Prefill for a new stack (from an app or custom template).
class StackDraft {
  const StackDraft({
    required this.name,
    required this.composeFile,
    this.variables = const [],
    this.note = '',
    this.fromAppTemplate = false,
  });

  final String name;
  final String composeFile;
  final List<TemplateEnv> variables;
  final String note;
  final bool fromAppTemplate;
}

enum _Source { editor, git }

/// Stack names become compose project names: lowercase letters, digits,
/// dashes and underscores, starting with a letter or digit.
String? validateStackName(String name) {
  if (name.isEmpty) return 'Give the stack a name.';
  if (!RegExp(r'^[a-z0-9][a-z0-9_-]*$').hasMatch(name)) {
    return 'Use lowercase letters, digits, - and _ (e.g. my-app).';
  }
  return null;
}

/// A v4 UUID for a new stack webhook.
String newWebhookId([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class StackEditorScreen extends ConsumerWidget {
  const StackEditorScreen({super.key, this.stackId, this.draft});

  /// Editing an existing stack when set.
  final int? stackId;
  final StackDraft? draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = stackId;
    if (id == null) return _Editor(draft: draft);
    final stack = ref.watch(stackDetailsProvider(id));
    final file = ref.watch(stackFileProvider(id));
    if (stack.hasValue && (file.hasValue || stack.value!.isGit)) {
      return _Editor(existing: stack.value, existingFile: file.value ?? '');
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Edit stack')),
      body: AsyncView(
        value: stack.hasError ? stack : file,
        onRetry: () {
          ref.invalidate(stackDetailsProvider(id));
          ref.invalidate(stackFileProvider(id));
        },
        builder: (context, _) =>
            const Center(child: CircularProgressIndicator()),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({this.existing, this.existingFile = '', this.draft});

  final PortainerStack? existing;
  final String existingFile;
  final StackDraft? draft;

  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  late final TextEditingController _name;
  late final TextEditingController _compose;
  late final TextEditingController _env;
  final TextEditingController _gitUrl = TextEditingController();
  final TextEditingController _gitRef =
      TextEditingController(text: 'refs/heads/main');
  final TextEditingController _gitPath =
      TextEditingController(text: 'docker-compose.yml');
  final TextEditingController _gitUser = TextEditingController();
  final TextEditingController _gitPassword = TextEditingController();
  final Map<String, TextEditingController> _templateVars = {};

  _Source _source = _Source.editor;
  bool _pullImage = false;
  bool _prune = false;
  bool _webhook = false;
  bool _busy = false;
  String? _error;

  bool get _editing => widget.existing != null;
  bool get _gitStack => widget.existing?.isGit ?? false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final draft = widget.draft;
    _name = TextEditingController(text: existing?.name ?? draft?.name ?? '');
    _compose = TextEditingController(
      text: existing != null ? widget.existingFile : (draft?.composeFile ?? ''),
    );
    _env = TextEditingController(
      text: existing == null ? '' : EnvVar.toLines(existing.env),
    );
    for (final variable in draft?.variables ?? const <TemplateEnv>[]) {
      if (variable.preset) continue;
      _templateVars[variable.name] =
          TextEditingController(text: variable.initialValue);
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _compose,
      _env,
      _gitUrl,
      _gitRef,
      _gitPath,
      _gitUser,
      _gitPassword,
      ..._templateVars.values,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  List<EnvVar> _collectEnv() {
    final vars = <String, String>{};
    for (final variable in widget.draft?.variables ?? const <TemplateEnv>[]) {
      if (variable.preset) vars[variable.name] = variable.initialValue;
    }
    _templateVars.forEach((name, controller) => vars[name] = controller.text);
    for (final item in EnvVar.parseLines(_env.text)) {
      vars[item.name] = item.value;
    }
    return vars.entries.map((e) => EnvVar(e.key, e.value)).toList();
  }

  String? _validate() {
    if (!_editing) {
      final nameError = validateStackName(_name.text.trim());
      if (nameError != null) return nameError;
    }
    if (_source == _Source.editor && !_gitStack) {
      if (_compose.text.trim().isEmpty) return 'The compose file is empty.';
      if (!_compose.text.contains('services:')) {
        return 'A compose file needs a "services:" section.';
      }
    }
    if (_source == _Source.git && !_editing) {
      if (!_gitUrl.text.trim().startsWith('http')) {
        return 'Enter the repository URL (https://…).';
      }
      if (_gitPath.text.trim().isEmpty) return 'Enter the compose file path.';
    }
    for (final item in EnvVar.parseLines(_env.text)) {
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(item.name)) {
        return 'Invalid variable name "${item.name}".';
      }
    }
    return null;
  }

  Future<void> _submit() async {
    final validation = _validate();
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final scope = await requireEnvironmentFor(ref);
      final api = scope.api;
      final env = _collectEnv();
      PortainerStack result;
      final existing = widget.existing;
      if (existing != null && existing.isGit) {
        result = await api.redeployGitStack(
          existing.id,
          environmentId: existing.endpointId,
          reference: existing.gitConfig!.referenceName,
          env: env,
          pullImage: _pullImage,
          prune: _prune,
        );
      } else if (existing != null) {
        result = await api.updateStack(
          existing.id,
          environmentId: existing.endpointId,
          composeFile: _compose.text,
          env: env,
          pullImage: _pullImage,
          prune: _prune,
        );
      } else if (_source == _Source.git) {
        result = await api.createGitStack(
          environmentId: scope.id,
          name: _name.text.trim(),
          repositoryUrl: _gitUrl.text.trim(),
          reference: _gitRef.text.trim(),
          composeFilePath: _gitPath.text.trim(),
          env: env,
          username: _gitUser.text.trim(),
          password: _gitPassword.text,
          webhookId: _webhook ? newWebhookId() : null,
        );
      } else {
        result = await api.createComposeStack(
          environmentId: scope.id,
          name: _name.text.trim(),
          composeFile: _compose.text,
          env: env,
          fromAppTemplate: widget.draft?.fromAppTemplate ?? false,
        );
      }
      refreshEnvironmentData(ref);
      if (!mounted) return;
      showMessage(context, _editing ? 'Stack updated.' : 'Stack deployed.');
      if (_editing) {
        context.pop();
      } else {
        context.pushReplacement('/stacks/${result.id}');
      }
    } catch (error) {
      refreshEnvironmentData(ref);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is AppError ? error.message : error.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final draft = widget.draft;
    final label = _editing ? (_gitStack ? 'Redeploy' : 'Update') : 'Deploy';
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Edit ${widget.existing!.name}' : 'New stack'),
        actions: [
          TextButton(onPressed: _busy ? null : _submit, child: Text(label)),
        ],
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  children: [
                    LinearProgressIndicator(),
                    SizedBox(height: 8),
                    Text('Deploying… pulling images can take a while.'),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: InlineError(message: _error!),
              ),
            if (draft != null && draft.note.isNotEmpty)
              SectionCard(
                title: 'About this template',
                children: [
                  Text(draft.note.replaceAll(RegExp(r'<[^>]+>'), '').trim()),
                ],
              ),
            if (!_editing)
              SectionCard(
                title: 'Stack',
                children: [
                  LabeledTextField(
                    label: 'Name',
                    controller: _name,
                    helperText: 'Lowercase, e.g. media-server',
                  ),
                  if (draft == null) ...[
                    const SizedBox(height: 8),
                    SegmentedButton<_Source>(
                      segments: const [
                        ButtonSegment(
                          value: _Source.editor,
                          icon: Icon(Icons.edit_note),
                          label: Text('Web editor'),
                        ),
                        ButtonSegment(
                          value: _Source.git,
                          icon: Icon(Icons.account_tree_outlined),
                          label: Text('Git repository'),
                        ),
                      ],
                      selected: {_source},
                      onSelectionChanged: (value) =>
                          setState(() => _source = value.first),
                    ),
                  ],
                ],
              ),
            if (_source == _Source.git && !_editing)
              SectionCard(
                title: 'Repository',
                children: [
                  LabeledTextField(
                    label: 'Repository URL',
                    controller: _gitUrl,
                    keyboardType: TextInputType.url,
                    helperText: 'https://github.com/owner/repo',
                  ),
                  LabeledTextField(
                    label: 'Reference',
                    controller: _gitRef,
                    helperText: 'refs/heads/main, refs/tags/v1.0, …',
                  ),
                  LabeledTextField(
                    label: 'Compose file path',
                    controller: _gitPath,
                  ),
                  LabeledTextField(
                    label: 'Username (private repos)',
                    controller: _gitUser,
                  ),
                  LabeledTextField(
                    label: 'Password or personal access token',
                    controller: _gitPassword,
                    obscureText: true,
                  ),
                  LabeledSwitch(
                    title: 'Create a redeploy webhook',
                    subtitle: 'A URL your CI can call to pull and redeploy.',
                    value: _webhook,
                    onChanged: (value) => setState(() => _webhook = value),
                  ),
                ],
              ),
            if (_source == _Source.editor && !_gitStack)
              SectionCard(
                title: 'Compose file',
                children: [
                  CodeEditor(
                    controller: _compose,
                    hintText: 'services:\n  web:\n    image: nginx:alpine\n'
                        '    ports:\n      - "8080:80"',
                  ),
                ],
              ),
            if (_gitStack)
              SectionCard(
                title: 'Git',
                subtitle: 'The compose file comes from the repository. Saving '
                    'pulls the latest commit and redeploys.',
                children: [
                  InfoRow(
                      label: 'Repository',
                      value: widget.existing!.gitConfig!.url),
                  InfoRow(
                    label: 'Reference',
                    value: widget.existing!.gitConfig!.referenceName,
                  ),
                ],
              ),
            if (_templateVars.isNotEmpty)
              SectionCard(
                title: 'Template settings',
                children: [
                  for (final variable
                      in draft!.variables.where((v) => !v.preset))
                    variable.options.isNotEmpty
                        ? LabeledDropdown<String>(
                            label: variable.label,
                            value: _templateVars[variable.name]!.text,
                            helperText: variable.description.isEmpty
                                ? null
                                : variable.description,
                            items: [
                              for (final option in variable.options)
                                DropdownMenuItem(
                                  value: option.value,
                                  child: Text(option.text),
                                ),
                            ],
                            onChanged: (value) => setState(() =>
                                _templateVars[variable.name]!.text =
                                    value ?? ''),
                          )
                        : LabeledTextField(
                            label: variable.label,
                            controller: _templateVars[variable.name]!,
                            helperText: variable.description.isEmpty
                                ? variable.name
                                : variable.description,
                          ),
                ],
              ),
            SectionCard(
              title: 'Environment variables',
              subtitle: 'One KEY=value per line. Use them in the compose file '
                  'as \${KEY}.',
              children: [
                LabeledTextField(
                  label: 'Variables',
                  controller: _env,
                  maxLines: 10,
                  minLines: 3,
                  monospace: true,
                ),
              ],
            ),
            if (_editing)
              SectionCard(
                title: 'Deploy options',
                children: [
                  LabeledSwitch(
                    title: 'Re-pull images',
                    subtitle: 'Fetch newer versions of every image.',
                    value: _pullImage,
                    onChanged: (value) => setState(() => _pullImage = value),
                  ),
                  LabeledSwitch(
                    title: 'Prune services',
                    subtitle: 'Remove containers of services no longer in '
                        'the file.',
                    value: _prune,
                    onChanged: (value) => setState(() => _prune = value),
                  ),
                ],
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: _busy ? null : _submit,
                icon: const Icon(Icons.rocket_launch_outlined),
                label: Text(label),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
