import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../core/localization.dart';
import '../core/record_sales.dart';
import '../core/record_sales_controller.dart';
import 'record_sales_queue_page.dart';
import 'widgets/widgets.dart';

/// Presents the record-sales queue and its notices — but only when
/// the app is ready to show them.
///
/// [isReady] is the gate: repository loaded, setup finished, and the
/// PIN lock open. While it is false, links still parse and queue in
/// the controller (so a cold link survives the lock screen), but
/// nothing is pushed and no notice is shown. The moment it turns
/// true — unlock, setup completion — whatever is waiting appears.
class RecordSalesCoordinator extends StatefulWidget {
  const RecordSalesCoordinator({
    super.key,
    required this.controller,
    required this.navigatorKey,
    required this.messengerKey,
    required this.lockedListenable,
    required this.readinessListenable,
    required this.isReady,
    required this.child,
  });

  final RecordSalesController controller;
  final GlobalKey<NavigatorState> navigatorKey;
  final GlobalKey<ScaffoldMessengerState> messengerKey;

  /// True while the PIN lock covers the app (see AppLockGate).
  final ValueListenable<bool> lockedListenable;

  /// Notifies when readiness may have changed for other reasons
  /// (the repository: setup finished, permissions intro done).
  final Listenable readinessListenable;

  final bool Function() isReady;
  final Widget child;

  @override
  State<RecordSalesCoordinator> createState() => _RecordSalesCoordinatorState();
}

class _RecordSalesCoordinatorState extends State<RecordSalesCoordinator> {
  bool _queueOpen = false;
  bool _checkScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_scheduleCheck);
    widget.lockedListenable.addListener(_scheduleCheck);
    widget.readinessListenable.addListener(_scheduleCheck);
    _scheduleCheck();
  }

  @override
  void didUpdateWidget(RecordSalesCoordinator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_scheduleCheck);
      widget.controller.addListener(_scheduleCheck);
    }
    if (oldWidget.lockedListenable != widget.lockedListenable) {
      oldWidget.lockedListenable.removeListener(_scheduleCheck);
      widget.lockedListenable.addListener(_scheduleCheck);
    }
    if (oldWidget.readinessListenable != widget.readinessListenable) {
      oldWidget.readinessListenable.removeListener(_scheduleCheck);
      widget.readinessListenable.addListener(_scheduleCheck);
    }
    // No unconditional check here: this runs on every parent rebuild,
    // and scheduling a frame from it would keep the app framing
    // forever. The listeners above cover every real change.
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scheduleCheck);
    widget.lockedListenable.removeListener(_scheduleCheck);
    widget.readinessListenable.removeListener(_scheduleCheck);
    super.dispose();
  }

  void _scheduleCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      _check();
    });
    // A warm link arrives outside any frame; without this the
    // post-frame check would wait for the next unrelated frame
    // (a touch, an animation) before the queue appears.
    WidgetsBinding.instance.scheduleFrame();
  }

  void _check() {
    if (!mounted || !widget.isReady()) return;
    _showNotices();
    if (!widget.controller.hasPending || _queueOpen) return;
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    _queueOpen = true;
    navigator
        .push(
          MaterialPageRoute<void>(
            builder: (_) => RecordSalesQueuePage(controller: widget.controller),
          ),
        )
        .whenComplete(() {
          _queueOpen = false;
          // Events may have arrived while the queue was closing
          // (or an Undo re-queued one); present them again.
          _scheduleCheck();
        });
  }

  void _showNotices() {
    if (!widget.controller.hasNotices) return;
    final messenger = widget.messengerKey.currentState;
    // No messenger yet (first frame): keep the notices queued.
    if (messenger == null) return;
    final notices = widget.controller.takeNotices();
    for (final notice in notices) {
      final (message, error) = switch (notice.kind) {
        RecordSalesNoticeKind.invalidLink => (
          'This sales link is not valid. Nothing was recorded.'.tr,
          true,
        ),
        RecordSalesNoticeKind.linkTooLarge => (
          'This sales link is too large. Nothing was recorded.'.tr,
          true,
        ),
        RecordSalesNoticeKind.tooManyEvents => (
          'This link has more than {count} sales. Nothing was '
                  'recorded; send it in smaller batches.'
              .trArgs({'count': RecordSalesLink.maxEvents}),
          true,
        ),
        RecordSalesNoticeKind.emptyLink => (
          'This sales link contains no sales.'.tr,
          true,
        ),
        RecordSalesNoticeKind.duplicatesSkipped => (
          '{count} sales in the link were already recorded or are '
                  'already in the queue, and were skipped.'
              .trArgs({'count': notice.count}),
          false,
        ),
      };
      showMessengerSnack(messenger, message, error: error);
    }
    // A link that queued nothing is finished once its notice has
    // been read: step back to the previous app (the controller
    // ignores this while a queue is live).
    widget.controller.noteNoticesShown(notices);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
