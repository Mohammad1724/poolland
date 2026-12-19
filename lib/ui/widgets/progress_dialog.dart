import 'package:flutter/material.dart';

import '../../core/localization.dart';
import '../design.dart';

/// Runs [task] behind a non-dismissible progress dialog.
///
/// Built for work that still runs on the UI isolate (the PDF report lays
/// itself out there because it reads the live repository): the dialog is
/// painted *before* the work starts, so the user sees that something is
/// happening and cannot tap the button again, instead of a silently frozen
/// screen. The dialog is closed whether [task] succeeds or throws.
Future<T> runWithProgressDialog<T>(
  BuildContext context,
  String message,
  Future<T> Function() task,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('progress_dialog'),
        content: Row(
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.6),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                message.tr,
                style: const TextStyle(fontSize: FontSizes.body),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // Let the dialog reach the screen before the synchronous work blocks
  // the frame pipeline.
  await WidgetsBinding.instance.endOfFrame;
  try {
    return await task();
  } finally {
    if (navigator.mounted && navigator.canPop()) navigator.pop();
  }
}
