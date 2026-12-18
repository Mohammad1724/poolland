import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../data/repository.dart';
import 'app_task_return.dart';
import 'record_sales.dart';

/// A user-facing outcome of ingesting a link, held until the app is
/// unlocked and ready to show it. Notices never carry usernames or
/// amounts, and even so they wait for the PIN: nothing about a link
/// is revealed on the lock screen.
enum RecordSalesNoticeKind {
  invalidLink,
  linkTooLarge,
  tooManyEvents,
  emptyLink,

  /// Events skipped because they were already recorded or are
  /// already waiting in the queue.
  duplicatesSkipped,
}

class RecordSalesNotice {
  const RecordSalesNotice(this.kind, {this.count = 0});

  final RecordSalesNoticeKind kind;
  final int count;
}

/// The confirmation queue behind `poolland://record-sales`.
///
/// Holds parsed events in memory until the user records, dismisses,
/// or cancels them. The queue itself is deliberately not persisted:
/// an unrecorded event is not consumed, so re-opening the same link
/// after a process death rebuilds the queue exactly, while a
/// recorded event's id is persisted (see LocalStore) and can never
/// be recorded twice.
class RecordSalesController extends ChangeNotifier {
  RecordSalesController(
    this._repo, {
    ReturnToPreviousAppScheduler? returnScheduler,
  }) : _returnScheduler = returnScheduler ?? appTaskReturn;

  final AppRepository _repo;
  final ReturnToPreviousAppScheduler _returnScheduler;
  final List<RecordSaleEvent> _pending = [];
  final List<RecordSalesNotice> _notices = [];

  /// A link brought poolland to the front for this queue. When the
  /// queue empties — every event recorded or dismissed, or the
  /// whole queue cancelled — the app steps back to the previous
  /// one instead of stranding the user in the ledger. Manual use
  /// never sets this: only a link arriving does, and an Undo that
  /// re-queues an event keeps the session alive for the re-record.
  /// A touch or a manual return to the app cancels the scheduled
  /// step-back (see app.dart); the session flag itself is cleared
  /// when the step-back actually happens.
  bool _returnSession = false;

  /// The last moment an Undo snackbar (saved sale, dismissed
  /// event) is still on screen. The step-back waits for it: going
  /// back sooner would hide the Undo the user may still want.
  DateTime? _undoWindowUntil;

  /// How long the Undo snackbar stays up (kSnackActionDuration in
  /// the widget layer), plus a small buffer so the bar is gone
  /// before the app steps back.
  static const Duration undoWindow = Duration(milliseconds: 5300);

  List<RecordSaleEvent> get pending => List.unmodifiable(_pending);
  bool get hasPending => _pending.isNotEmpty;

  /// Schedule the step-back to the previous app, if this queue
  /// came from a link and nothing is left in it. The delay is
  /// whatever is left of the Undo window — zero after a plain
  /// cancel, where no snackbar is up and waiting would only feel
  /// like the app ignoring the close.
  void _maybeScheduleReturn() {
    if (!_returnSession || _pending.isNotEmpty) return;
    final until = _undoWindowUntil;
    var delay = Duration.zero;
    if (until != null) {
      delay = until.difference(DateTime.now());
      if (delay.isNegative) delay = Duration.zero;
    }
    _returnScheduler.schedule(
      delay,
      onFired: () {
        _returnSession = false;
        _undoWindowUntil = null;
      },
    );
  }

  /// The coordinator has shown [notices] (after the PIN gate). A
  /// link that queued nothing — all duplicates, or refused — opens
  /// no queue, so this notice is the whole visit: once it has had
  /// its reading time, step back like a finished queue. Notices
  /// shown beside a live queue schedule nothing; the queue's own
  /// emptying does.
  void noteNoticesShown(List<RecordSalesNotice> notices) {
    if (!_returnSession || _pending.isNotEmpty || notices.isEmpty) return;
    // Error notices stay up longer than confirmations
    // (kSnackErrorDuration / kSnackDuration in the widget layer).
    final longest =
        notices.any((n) => n.kind != RecordSalesNoticeKind.duplicatesSkipped)
        ? const Duration(milliseconds: 6300)
        : const Duration(milliseconds: 4300);
    final until = DateTime.now().add(longest);
    if (_undoWindowUntil == null || until.isAfter(_undoWindowUntil!)) {
      _undoWindowUntil = until;
    }
    _maybeScheduleReturn();
  }

  @override
  void dispose() {
    _returnScheduler.cancel();
    super.dispose();
  }

  /// Parse one delivered link and queue what is new.
  ///
  /// Returns how many events were queued. A refused link queues
  /// nothing and leaves a notice; already-recorded and
  /// already-queued ids are skipped with a notice, never re-queued.
  int ingest(String uri) {
    // A link arriving is what brought poolland to the front —
    // even a refused or all-duplicates one, whose notice is then
    // the whole visit. A new link also supersedes any step-back
    // scheduled for the previous queue.
    _returnSession = true;
    _returnScheduler.cancel();
    final result = RecordSalesLink.parse(uri);
    if (!result.isOk) {
      _notices.add(
        RecordSalesNotice(switch (result.error!) {
          RecordSalesParseError.invalid => RecordSalesNoticeKind.invalidLink,
          RecordSalesParseError.tooLarge => RecordSalesNoticeKind.linkTooLarge,
          RecordSalesParseError.tooManyEvents =>
            RecordSalesNoticeKind.tooManyEvents,
          RecordSalesParseError.empty => RecordSalesNoticeKind.emptyLink,
        }),
      );
      notifyListeners();
      return 0;
    }
    var added = 0;
    var skipped = result.duplicateIdsInPayload;
    for (final event in result.events) {
      if (_repo.isRecordSaleConsumed(event.eventId) ||
          _pending.any((e) => e.eventId == event.eventId)) {
        skipped++;
        continue;
      }
      _pending.add(event);
      added++;
    }
    if (skipped > 0) {
      _notices.add(
        RecordSalesNotice(
          RecordSalesNoticeKind.duplicatesSkipped,
          count: skipped,
        ),
      );
    }
    notifyListeners();
    return added;
  }

  /// Notices waiting to be shown; draining is the coordinator's job,
  /// once the app is unlocked and a messenger exists.
  List<RecordSalesNotice> takeNotices() {
    final notices = List<RecordSalesNotice>.of(_notices);
    _notices.clear();
    return notices;
  }

  bool get hasNotices => _notices.isNotEmpty;

  /// The sale for [event] is saved: persist its id as consumed, then
  /// drop it from the queue. Persisting first means a failure here
  /// leaves the event queued for a retry, and the sale form's
  /// deterministic operation id makes that retry land on the same
  /// sale instead of a second one.
  Future<void> markConsumed(RecordSaleEvent event) async {
    await _repo.markRecordSaleConsumed(event.eventId);
    _pending.removeWhere((e) => e.eventId == event.eventId);
    // The form shows its Undo snackbar as it closes; if this was
    // the last event, the step-back waits for that window.
    _undoWindowUntil = DateTime.now().add(undoWindow);
    notifyListeners();
    _maybeScheduleReturn();
  }

  /// Remove one event without recording it. Its id is not consumed:
  /// re-opening the link queues it again.
  void dismiss(RecordSaleEvent event) {
    final before = _pending.length;
    _pending.removeWhere((e) => e.eventId == event.eventId);
    if (_pending.length == before) return;
    // The dismiss Undo snackbar gets the same protection as the
    // saved sale's.
    _undoWindowUntil = DateTime.now().add(undoWindow);
    notifyListeners();
    _maybeScheduleReturn();
  }

  /// Put a dismissed event back (the dismiss snack's Undo).
  void restoreDismissed(RecordSaleEvent event, int index) {
    if (_pending.any((e) => e.eventId == event.eventId)) return;
    _pending.insert(index.clamp(0, _pending.length), event);
    // Back in the link's queue: no step-back until it empties
    // again, and the session survives for that moment.
    _returnSession = true;
    _returnScheduler.cancel();
    notifyListeners();
  }

  /// Cancel the whole queue: nothing is recorded and no id is
  /// consumed, so the same link can be opened again later.
  void clearPending() {
    if (_pending.isEmpty) return;
    _pending.clear();
    notifyListeners();
    // Closing the queue is leaving the link's visit: step back
    // too, waiting only for an Undo window still on screen from
    // an earlier save in this batch.
    _maybeScheduleReturn();
  }

  /// The user undid a just-recorded sale: un-consume its id and put
  /// the event back at the head of the queue to record again.
  Future<void> requeueAfterUndo(RecordSaleEvent event) async {
    await _repo.unmarkRecordSaleConsumed(event.eventId);
    if (!_pending.any((e) => e.eventId == event.eventId)) {
      _pending.insert(0, event);
    }
    // The Undo tap itself cancelled the scheduled step-back (any
    // touch does); the session stays alive so re-recording this
    // event steps back when the queue empties again.
    _returnSession = true;
    _returnScheduler.cancel();
    notifyListeners();
  }
}
