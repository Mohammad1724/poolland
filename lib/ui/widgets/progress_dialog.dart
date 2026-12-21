import 'package:material_ui/material_ui.dart';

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
  // The dialog's own route, captured as it builds. Dismissal must target
  // this route and nothing else: a blind navigator.pop() in the finally
  // pops whatever happens to be on top when the task ends — the page
  // underneath if something already closed the dialog, or a sheet/queue
  // pushed over it while the task ran (leaving the non-dismissible dialog
  // wedged on screen).
  Route<void>? dialogRoute;
  showDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (ctx) {
      dialogRoute = ModalRoute.of<void>(ctx);
      return PopScope(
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
      );
    },
  );
  // Let the dialog reach the screen before the synchronous work blocks
  // the frame pipeline. This frame is also what builds the dialog, so
  // [dialogRoute] is captured before the task starts.
  await WidgetsBinding.instance.endOfFrame;
  try {
    return await task();
  } finally {
    final route = dialogRoute;
    // Already gone (popped by someone else, or never built): nothing to
    // close, and the routes underneath must be left alone.
    if (navigator.mounted && route != null && route.isActive) {
      if (route.isCurrent) {
        navigator.pop();
      } else {
        // Something was pushed over the dialog while the task ran:
        // remove the dialog from beneath it instead of popping that
        // route and stranding the dialog.
        navigator.removeRoute(route);
      }
    }
  }
}
