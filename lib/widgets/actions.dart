import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/env_providers.dart';
import 'app_dialogs.dart';

/// Runs a change against the server with a blocking progress dialog, shows
/// the outcome and refreshes the environment's data. Returns true on success.
Future<bool> runAction(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function() action, {
  String? progress,
  String? success,
  bool refresh = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  var dialogOpen = false;
  if (progress != null) {
    dialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              const SizedBox(width: 16),
              Expanded(child: Text(progress)),
            ],
          ),
        ),
      ),
    );
  }
  try {
    await action();
    if (dialogOpen) navigator.pop();
    dialogOpen = false;
    if (refresh) refreshEnvironmentData(ref);
    if (success != null && context.mounted) showMessage(context, success);
    return true;
  } catch (error) {
    if (dialogOpen) navigator.pop();
    if (refresh) refreshEnvironmentData(ref);
    if (context.mounted) showErrorSnack(context, error);
    return false;
  }
}
