import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/env_providers.dart';
import '../../app/providers.dart';
import '../../core/errors.dart';
import '../../core/http_client.dart';
import '../../data/models/models.dart';
import '../../widgets/form_fields.dart';

class PullImageScreen extends ConsumerStatefulWidget {
  const PullImageScreen({super.key, this.initial});

  final String? initial;

  @override
  ConsumerState<PullImageScreen> createState() => _PullImageScreenState();
}

class _PullImageScreenState extends ConsumerState<PullImageScreen> {
  late final TextEditingController _image;
  int? _registryId;
  CancelToken? _cancel;
  PullProgress? _progress;
  String? _error;
  bool _done = false;

  bool get _pulling => _cancel != null && !_done;

  @override
  void initState() {
    super.initState();
    _image = TextEditingController(text: widget.initial ?? '');
  }

  @override
  void dispose() {
    _cancel?.cancel();
    _image.dispose();
    super.dispose();
  }

  Future<void> _pull() async {
    final reference = _image.text.trim();
    if (reference.isEmpty) {
      setState(() => _error = 'Enter an image, e.g. nginx:alpine.');
      return;
    }
    final cancel = CancelToken();
    setState(() {
      _cancel = cancel;
      _error = null;
      _progress = null;
      _done = false;
    });
    try {
      final env = await requireEnvironmentFor(ref);
      await for (final progress in env.docker
          .pullImage(reference, cancelToken: cancel, registryId: _registryId)) {
        if (!mounted) return;
        setState(() => _progress = progress);
        if (progress.error != null) {
          throw AppError(AppErrorKind.server, progress.error!);
        }
      }
      if (!mounted) return;
      setState(() => _done = true);
      refreshEnvironmentData(ref);
    } catch (error) {
      if (!mounted) return;
      final cancelled = error is DioException && CancelToken.isCancel(error);
      setState(() {
        _cancel = null;
        _error = cancelled ? 'Pull cancelled.' : mapError(error).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final registries = ref.watch(registriesProvider).value ?? const [];
    final progress = _progress;
    return Scaffold(
      appBar: AppBar(title: const Text('Pull image')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          SectionCard(
            title: 'Image',
            children: [
              LabeledTextField(
                label: 'Image',
                controller: _image,
                helperText: 'nginx:alpine, ghcr.io/owner/app:1.2, '
                    'registry.local:5000/tool',
                enabled: !_pulling,
              ),
              LabeledDropdown<int?>(
                label: 'Registry credentials',
                value: _registryId,
                enabled: !_pulling,
                helperText: 'For private images, pick a registry saved in '
                    'Portainer.',
                items: [
                  const DropdownMenuItem(value: null, child: Text('Anonymous')),
                  for (final registry in registries)
                    DropdownMenuItem(
                      value: registry.id,
                      child: Text('${registry.name} (${registry.url})'),
                    ),
                ],
                onChanged: (value) => setState(() => _registryId = value),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: InlineError(message: _error!),
            ),
          if (progress != null)
            SectionCard(
              title: _done ? 'Pulled' : 'Pulling…',
              children: [
                LinearProgressIndicator(value: _done ? 1 : progress.fraction),
                const SizedBox(height: 8),
                Text(progress.status),
                Text(
                  '${progress.layers.length} layers',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _pulling
                ? OutlinedButton.icon(
                    onPressed: () => _cancel?.cancel(),
                    icon: const Icon(Icons.close),
                    label: const Text('Cancel'),
                  )
                : FilledButton.icon(
                    onPressed: _pull,
                    icon: const Icon(Icons.download),
                    label: Text(_done ? 'Pull again' : 'Pull'),
                  ),
          ),
        ],
      ),
    );
  }
}
