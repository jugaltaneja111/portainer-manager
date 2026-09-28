import 'package:flutter/material.dart';

import '../core/errors.dart';

void showMessage(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

void showErrorSnack(BuildContext context, Object error) {
  if (!context.mounted) return;
  final appError = error is AppError ? error : null;
  final text = appError == null
      ? error.toString()
      : '${appError.title}: ${appError.message}';
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: Theme.of(context).colorScheme.errorContainer,
        duration: const Duration(seconds: 6),
      ),
    );
}

Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.error,
                )
              : null,
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

Future<String?> promptText(
  BuildContext context, {
  required String title,
  String? message,
  String? initialValue,
  String label = 'Value',
  String? helperText,
  String confirmLabel = 'Save',
  bool obscure = false,
  bool required = true,
}) async {
  final controller = TextEditingController(text: initialValue ?? '');
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) {
      String? errorText;
      return StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (message != null) ...[
                Text(message),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: obscure,
                decoration: InputDecoration(
                  labelText: label,
                  helperText: helperText,
                  errorText: errorText,
                ),
                onSubmitted: (_) {
                  final text = controller.text.trim();
                  if (required && text.isEmpty) {
                    setState(() => errorText = 'This field is required');
                    return;
                  }
                  Navigator.of(dialogContext).pop(text);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final text = controller.text.trim();
                if (required && text.isEmpty) {
                  setState(() => errorText = 'This field is required');
                  return;
                }
                Navigator.of(dialogContext).pop(text);
              },
              child: Text(confirmLabel),
            ),
          ],
        ),
      );
    },
  );
  controller.dispose();
  return result;
}

Future<List<String>?> editStringList(
  BuildContext context, {
  required String title,
  List<String> initial = const [],
  String label = 'One entry per line',
  String? helperText,
  String confirmLabel = 'Save',
  bool splitOnCommas = true,
}) async {
  final controller = TextEditingController(text: initial.join('\n'));
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 10,
          minLines: 4,
          decoration: InputDecoration(
            labelText: label,
            helperText: helperText,
            alignLabelWithHint: true,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(controller.text),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  controller.dispose();
  if (result == null) return null;
  return result
      .split(RegExp(splitOnCommas ? r'[\n,]' : r'\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList(growable: false);
}
