import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../core/formatters.dart';
import '../../data/api/portainer_api.dart';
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

/// True when [latest], the stack as it is on the server now, was changed by
/// someone else since the editor loaded [opened], and saving would undo that.
/// A server copy that equals one of [own], what this editor is about to save
/// or tried to save before, is no conflict: a deploy can fail, or its answer
/// get lost, after Portainer has stored the file.
bool stackChangedElsewhere({
  required StackSnapshot opened,
  required StackSnapshot latest,
  required List<(String composeFile, List<EnvVar> env)> own,
}) {
  final file = latest.composeFile;
  if (file != opened.composeFile && own.every((o) => o.$1 != file)) return true;
  final variables = EnvVar.toLines(latest.stack.env);
  return variables != EnvVar.toLines(opened.stack.env) &&
      own.every((o) => EnvVar.toLines(o.$2) != variables);
}

enum _Conflict { load, overwrite }

class StackEditorScreen extends ConsumerWidget {
  const StackEditorScreen({super.key, this.stackId, this.draft});

  /// Editing an existing stack when set.
  final int? stackId;
  final StackDraft? draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = stackId;
    if (id == null) return _Editor(draft: draft);
    final snapshot = ref.watch(stackForEditingProvider(id));
    if (snapshot.hasValue) return _Editor(opened: snapshot.value);
    return Scaffold(
      appBar: AppBar(title: const Text('Edit stack')),
      body: AsyncView(
        value: snapshot,
        onRetry: () => ref.invalidate(stackForEditingProvider(id)),
        builder: (context, _) =>
            const Center(child: CircularProgressIndicator()),
      ),
    );
  }
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor({this.opened, this.draft});

  /// The existing stack when editing one.
  final StackSnapshot? opened;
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

  /// Null until the switch is touched: the stack's saved setting applies.
  bool? _pruneChoice;
  bool _webhook = false;
  bool _busy = false;
  String? _error;

  /// What earlier, failed tries sent.
  final List<(String, List<EnvVar>)> _sent = [];

  /// The server's version this editor's text is based on.
  late StackSnapshot? _opened = widget.opened;

  PortainerStack? get _existing => _opened?.stack;
  bool get _editing => _opened != null;
  bool get _gitStack => _existing?.isGit ?? false;
  bool get _prune => _pruneChoice ?? _existing?.prune ?? false;

  @override
  void initState() {
    super.initState();
    final existing = _existing;
    final draft = widget.draft;
    _name = TextEditingController(text: existing?.name ?? draft?.name ?? '');
    _compose = TextEditingController(
      text: _opened?.composeFile ?? draft?.composeFile ?? '',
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

  /// Looks at the server once more before saving. Returns the version to save
  /// over, or null when the user chose not to save.
  Future<StackSnapshot?> _checkForNewerVersion(
    PortainerApi api,
    StackSnapshot opened,
    List<EnvVar> env,
  ) async {
    final latest = await fetchStackSnapshot(api, opened.stack.id);
    if (!stackChangedElsewhere(
      opened: opened,
      latest: latest,
      own: [(_gitStack ? '' : _compose.text, env), ..._sent],
    )) {
      return latest;
    }
    if (!mounted) return null;
    // Nothing is being deployed while the question is open.
    setState(() => _busy = false);
    final stack = latest.stack;
    final by = stack.updatedBy;
    final choice = await showDialog<_Conflict>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('This stack was changed elsewhere'),
        content: Text(
          '${stack.name} was updated '
          '${stack.updated == null ? '' : 'on ${formatDateTime(stack.updated)} '}'
          '${by == null ? '' : 'by $by '}'
          'after you opened it here.\n\n'
          'Loading the newer version drops your changes. Saving yours '
          'replaces the newer version.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(_Conflict.overwrite),
            child: const Text('Save mine'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(_Conflict.load),
            child: const Text('Load newer'),
          ),
        ],
      ),
    );
    if (choice == _Conflict.overwrite) {
      if (mounted) setState(() => _busy = true);
      return latest;
    }
    if (choice == _Conflict.load && mounted) {
      setState(() {
        _opened = latest;
        _compose.text = latest.composeFile;
        _env.text = EnvVar.toLines(stack.env);
        _pruneChoice = null;
      });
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
      PortainerStack? existing;
      final opened = _opened;
      if (opened != null) {
        final latest = await _checkForNewerVersion(api, opened, env);
        if (!mounted) return;
        if (latest == null) {
          setState(() => _busy = false);
          return;
        }
        // From here on this is the version being saved over. It also has the
        // current prune setting and Git reference.
        _opened = latest;
        existing = latest.stack;
        _sent.add((_gitStack ? '' : _compose.text, env));
      }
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
        title: Text(_editing ? 'Edit ${_existing!.name}' : 'New stack'),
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
                      label: 'Repository', value: _existing!.gitConfig!.url),
                  InfoRow(
                    label: 'Reference',
                    value: _existing!.gitConfig!.referenceName,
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
                    onChanged: (value) => setState(() => _pruneChoice = value),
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
