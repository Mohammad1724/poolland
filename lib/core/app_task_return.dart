import 'dart:async';

import 'package:flutter/services.dart';

import 'platform_info.dart';

/// Returning to whatever app was in front before poolland.
///
/// Two flows bring poolland to the front for one job and should hand
/// the screen back when the job is done instead of stranding the
/// user in the ledger: a `poolland://record-sales` link from the
/// panel manager, and a bank-SMS notification tap. Android's
/// `moveTaskToBack` is exactly that hand-back: poolland's task
/// steps behind the previous one (the panel manager, the previous
/// app, or the launcher) without destroying anything — state, the
/// PIN lock's background grace, and unsaved queue items all behave
/// as if the user had pressed Home.
///
/// The return is usually scheduled a few seconds out, never
/// immediate: the confirmation snackbar (and its Undo) has to stay
/// reachable for its whole window. Any touch on the app, or the
/// user leaving and coming back by hand, cancels a scheduled
/// return — from that moment they are using poolland manually and
/// it must not vanish under them (wired in app.dart).
class ReturnToPreviousAppScheduler {
  ReturnToPreviousAppScheduler({Future<bool> Function()? mover})
    : _mover = mover ?? _moveTaskToBack;

  static const MethodChannel _channel = MethodChannel('poolland/app_task');

  final Future<bool> Function() _mover;
  Timer? _timer;
  void Function()? _onFired;

  bool get isScheduled => _timer?.isActive ?? false;

  /// Step back after [delay], replacing any return already
  /// scheduled. [onFired] runs when the step-back is actually
  /// performed (not when it is cancelled), so callers can close
  /// out the session that asked for it.
  void schedule(Duration delay, {void Function()? onFired}) {
    _timer?.cancel();
    _onFired = onFired;
    _timer = Timer(delay, () {
      _timer = null;
      final fired = _onFired;
      _onFired = null;
      unawaited(_mover());
      fired?.call();
    });
  }

  /// Drop a scheduled return. The user touched the app or came
  /// back to it by hand: manual use wins.
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _onFired = null;
  }

  static Future<bool> _moveTaskToBack() async {
    if (!isAndroidPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('moveTaskToBack') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// The one scheduler every return flow shares, so a touch or a
/// manual return to the app cancels whichever return is pending.
final ReturnToPreviousAppScheduler appTaskReturn =
    ReturnToPreviousAppScheduler();
