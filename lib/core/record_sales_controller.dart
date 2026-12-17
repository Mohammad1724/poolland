import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../data/repository.dart';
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
  RecordSalesController(this._repo);

  final AppRepository _repo;
  final List<RecordSaleEvent> _pending = [];
  final List<RecordSalesNotice> _notices = [];

  List<RecordSaleEvent> get pending => List.unmodifiable(_pending);
  bool get hasPending => _pending.isNotEmpty;

  /// Parse one delivered link and queue what is new.
  ///
  /// Returns how many events were queued. A refused link queues
  /// nothing and leaves a notice; already-recorded and
  /// already-queued ids are skipped with a notice, never re-queued.
  int ingest(String uri) {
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
    notifyListeners();
  }

  /// Remove one event without recording it. Its id is not consumed:
  /// re-opening the link queues it again.
  void dismiss(RecordSaleEvent event) {
    final before = _pending.length;
    _pending.removeWhere((e) => e.eventId == event.eventId);
    if (_pending.length != before) notifyListeners();
  }

  /// Put a dismissed event back (the dismiss snack's Undo).
  void restoreDismissed(RecordSaleEvent event, int index) {
    if (_pending.any((e) => e.eventId == event.eventId)) return;
    _pending.insert(index.clamp(0, _pending.length), event);
    notifyListeners();
  }

  /// Cancel the whole queue: nothing is recorded and no id is
  /// consumed, so the same link can be opened again later.
  void clearPending() {
    if (_pending.isEmpty) return;
    _pending.clear();
    notifyListeners();
  }

  /// The user undid a just-recorded sale: un-consume its id and put
  /// the event back at the head of the queue to record again.
  Future<void> requeueAfterUndo(RecordSaleEvent event) async {
    await _repo.unmarkRecordSaleConsumed(event.eventId);
    if (!_pending.any((e) => e.eventId == event.eventId)) {
      _pending.insert(0, event);
    }
    notifyListeners();
  }
}
