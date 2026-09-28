import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../data/models/models.dart';
import '../../widgets/app_dialogs.dart';
import '../../widgets/form_fields.dart';
import 'container_form.dart';

/// Creates a container from scratch, from an app template, or as an edited
/// copy of an existing container ("duplicate / edit").
class ContainerCreateScreen extends ConsumerStatefulWidget {
  const ContainerCreateScreen({super.key, this.source, this.template});

  /// Existing container to copy.
  final ContainerDetails? source;
  final AppTemplate? template;

  @override
  ConsumerState<ContainerCreateScreen> createState() =>
      _ContainerCreateScreenState();
}

class _ContainerCreateScreenState extends ConsumerState<ContainerCreateScreen> {
  late final ContainerForm _form;
  late final TextEditingController _name;
  late final TextEditingController _image;
  late final TextEditingController _command;
  late final TextEditingController _entrypoint;
  late final TextEditingController _workingDir;
  late final TextEditingController _user;
  late final TextEditingController _hostname;
  late final TextEditingController _ports;
  late final TextEditingController _env;
  late final TextEditingController _labels;
  late final TextEditingController _volumes;
  late final TextEditingController _memory;
  late final TextEditingController _cpus;

  bool _busy = false;
  String? _status;
  String? _error;

  bool get _duplicating => widget.source != null;

  @override
  void initState() {
    super.initState();
    _form = widget.source != null
        ? ContainerForm.fromDetails(widget.source!)
        : widget.template != null
            ? ContainerForm.fromTemplate(widget.template!)
            : ContainerForm();
    _name = TextEditingController(text: _form.name);
    _image = TextEditingController(text: _form.image);
    _command = TextEditingController(text: _form.command);
    _entrypoint = TextEditingController(text: _form.entrypoint);
    _workingDir = TextEditingController(text: _form.workingDir);
    _user = TextEditingController(text: _form.user);
    _hostname = TextEditingController(text: _form.hostname);
    _ports = TextEditingController(text: _form.ports.join('\n'));
    _env = TextEditingController(text: _form.env.join('\n'));
    _labels = TextEditingController(text: _form.labels.join('\n'));
    _volumes = TextEditingController(text: _form.volumes.join('\n'));
    _memory = TextEditingController(
        text: _form.memoryMb > 0 ? '${_form.memoryMb}' : '');
    _cpus = TextEditingController(
        text: _form.cpus > 0 ? _form.cpus.toStringAsFixed(2) : '');
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _image,
      _command,
      _entrypoint,
      _workingDir,
      _user,
      _hostname,
      _ports,
      _env,
      _labels,
      _volumes,
      _memory,
      _cpus,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  List<String> _lines(TextEditingController controller) => controller.text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  void _collect() {
    _form
      ..name = _name.text.trim()
      ..image = _image.text.trim()
      ..command = _command.text.trim()
      ..entrypoint = _entrypoint.text.trim()
      ..workingDir = _workingDir.text.trim()
      ..user = _user.text.trim()
      ..hostname = _hostname.text.trim()
      ..ports = _lines(_ports)
      ..env = _lines(_env)
      ..labels = _lines(_labels)
      ..volumes = _lines(_volumes)
      ..memoryMb = int.tryParse(_memory.text.trim()) ?? 0
      ..cpus = double.tryParse(_cpus.text.trim()) ?? 0;
  }

  Future<void> _submit() async {
    _collect();
    final validation = _form.validate();
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    final source = widget.source;
    final replacing = source != null && _form.name == source.name;
    if (replacing) {
      final ok = await confirmAction(
        context,
        title: 'Replace "${source.name}"?',
        message: 'The existing container is renamed, the new one is created '
            'with this name and started, and then the old one is removed. '
            'If anything fails, the old container is restored.',
        confirmLabel: 'Replace',
        destructive: true,
      );
      if (!ok) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final env = await requireEnvironmentFor(ref);
      final docker = env.docker;

      if (_form.pullImage) {
        setState(() => _status = 'Pulling ${_form.image}…');
        final cancel = CancelToken();
        await for (final progress
            in docker.pullImage(_form.image, cancelToken: cancel)) {
          if (!mounted) {
            cancel.cancel();
            return;
          }
          if (progress.error != null) {
            throw AppError(AppErrorKind.server, progress.error!);
          }
          setState(() => _status = progress.status);
        }
      }

      String? parkedName;
      if (replacing) {
        parkedName =
            '${source.name}-old-${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
        setState(() => _status = 'Moving the old container aside…');
        if (source.running) await docker.stopContainer(source.id);
        await docker.renameContainer(source.id, parkedName);
      }

      String? newId;
      try {
        setState(() => _status = 'Creating…');
        newId = await docker.createContainer(
          _form.toCreateBody(),
          name: _form.name.isEmpty ? null : _form.name,
        );
        if (_form.startAfterCreate) {
          setState(() => _status = 'Starting…');
          await docker.startContainer(newId);
        }
      } catch (error) {
        if (replacing) {
          // Put the original back the way it was.
          try {
            if (newId != null) {
              await docker.removeContainer(newId, force: true);
            }
            await docker.renameContainer(source.id, source.name);
            if (source.running) await docker.startContainer(source.id);
          } catch (_) {}
        }
        rethrow;
      }
      if (replacing) {
        setState(() => _status = 'Removing the old container…');
        await docker.removeContainer(source.id, force: true);
      }
      refreshEnvironmentData(ref);
      if (!mounted) return;
      showMessage(context, 'Container created.');
      context.pushReplacement('/containers/$newId');
    } catch (error) {
      refreshEnvironmentData(ref);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _status = null;
        _error = mapErrorMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final networks = ref.watch(networksProvider).value ?? const [];
    final networkNames = {
      'bridge',
      'host',
      'none',
      ...networks.map((n) => n.name),
      _form.network,
    }.toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(_duplicating ? 'Duplicate / edit' : 'New container'),
        actions: [
          TextButton(
            onPressed: _busy ? null : _submit,
            child: Text(_duplicating ? 'Deploy' : 'Create'),
          ),
        ],
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            if (_busy)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  children: [
                    const LinearProgressIndicator(),
                    const SizedBox(height: 8),
                    Text(_status ?? 'Working…'),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: InlineError(message: _error!),
              ),
            if (widget.template?.note.isNotEmpty ?? false)
              SectionCard(
                title: widget.template!.title,
                children: [Text(_stripHtml(widget.template!.note))],
              ),
            SectionCard(
              title: 'Image',
              children: [
                LabeledTextField(
                  label: 'Name',
                  controller: _name,
                  helperText: _duplicating
                      ? 'Keep the same name to replace the original.'
                      : 'Optional; Docker picks one when empty.',
                ),
                LabeledTextField(
                  label: 'Image',
                  controller: _image,
                  helperText: 'e.g. nginx:alpine or ghcr.io/owner/app:1.2',
                ),
                LabeledSwitch(
                  title: 'Always pull the image',
                  subtitle: 'Fetch the newest version before creating.',
                  value: _form.pullImage,
                  onChanged: (value) => setState(() => _form.pullImage = value),
                ),
              ],
            ),
            SectionCard(
              title: 'Ports',
              subtitle:
                  'One per line: 8080:80, 127.0.0.1:5432:5432, 53:53/udp. '
                  'Only a container port exposes it without publishing.',
              children: [
                LabeledTextField(
                  label: 'Port mappings',
                  controller: _ports,
                  maxLines: 6,
                  minLines: 2,
                  monospace: true,
                ),
                LabeledSwitch(
                  title: 'Publish all exposed ports',
                  subtitle: 'Random host ports for every EXPOSE in the image.',
                  value: _form.publishAllPorts,
                  onChanged: (value) =>
                      setState(() => _form.publishAllPorts = value),
                ),
              ],
            ),
            SectionCard(
              title: 'Volumes',
              subtitle:
                  'One per line: data:/var/lib/app, /srv/conf:/etc/app:ro',
              children: [
                LabeledTextField(
                  label: 'Mounts',
                  controller: _volumes,
                  maxLines: 6,
                  minLines: 2,
                  monospace: true,
                ),
              ],
            ),
            SectionCard(
              title: 'Environment',
              subtitle: 'One KEY=value per line',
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
            SectionCard(
              title: 'Network & restart',
              children: [
                LabeledDropdown<String>(
                  label: 'Network',
                  value: _form.network,
                  items: [
                    for (final name in networkNames)
                      DropdownMenuItem(value: name, child: Text(name)),
                  ],
                  onChanged: (value) =>
                      setState(() => _form.network = value ?? 'bridge'),
                ),
                LabeledTextField(label: 'Hostname', controller: _hostname),
                LabeledDropdown<String>(
                  label: 'Restart policy',
                  value: _form.restartPolicy,
                  items: [
                    for (final policy in ContainerForm.restartPolicies)
                      DropdownMenuItem(value: policy, child: Text(policy)),
                  ],
                  onChanged: (value) =>
                      setState(() => _form.restartPolicy = value ?? 'no'),
                ),
              ],
            ),
            SectionCard(
              title: 'Command',
              children: [
                LabeledTextField(
                  label: 'Command',
                  controller: _command,
                  monospace: true,
                  helperText: 'Overrides the image CMD. Quotes group words.',
                ),
                LabeledTextField(
                  label: 'Entrypoint',
                  controller: _entrypoint,
                  monospace: true,
                ),
                LabeledTextField(
                  label: 'Working directory',
                  controller: _workingDir,
                  monospace: true,
                ),
                LabeledTextField(label: 'User', controller: _user),
                LabeledSwitch(
                  title: 'Interactive (-it)',
                  subtitle: 'Allocate a TTY and keep stdin open.',
                  value: _form.interactive,
                  onChanged: (value) =>
                      setState(() => _form.interactive = value),
                ),
              ],
            ),
            SectionCard(
              title: 'Resources & security',
              children: [
                LabeledTextField(
                  label: 'Memory limit (MB)',
                  controller: _memory,
                  keyboardType: TextInputType.number,
                  helperText: 'Empty or 0 for no limit.',
                ),
                LabeledTextField(
                  label: 'CPU limit',
                  controller: _cpus,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  helperText: 'Number of CPUs, e.g. 0.5. Empty for no limit.',
                ),
                LabeledSwitch(
                  title: 'Privileged',
                  subtitle: 'Full access to the host. Avoid unless required.',
                  value: _form.privileged,
                  onChanged: (value) =>
                      setState(() => _form.privileged = value),
                ),
              ],
            ),
            SectionCard(
              title: 'Labels',
              subtitle: 'One key=value per line',
              children: [
                LabeledTextField(
                  label: 'Labels',
                  controller: _labels,
                  maxLines: 6,
                  minLines: 2,
                  monospace: true,
                ),
              ],
            ),
            SectionCard(
              title: 'After creating',
              children: [
                LabeledSwitch(
                  title: 'Start the container',
                  value: _form.startAfterCreate,
                  onChanged: (value) =>
                      setState(() => _form.startAfterCreate = value),
                ),
                LabeledSwitch(
                  title: 'Remove when it stops',
                  subtitle:
                      'Like docker run --rm. Disables the restart policy.',
                  value: _form.autoRemove,
                  onChanged: (value) =>
                      setState(() => _form.autoRemove = value),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: _busy ? null : _submit,
                icon: const Icon(Icons.rocket_launch_outlined),
                label: Text(_duplicating ? 'Deploy' : 'Create container'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String mapErrorMessage(Object error) =>
    error is AppError ? error.message : error.toString();

String _stripHtml(String html) =>
    html.replaceAll(RegExp(r'<[^>]+>'), '').replaceAll('&nbsp;', ' ').trim();
