import 'package:flutter/services.dart';

import 'platform_info.dart';

/// Mirrors the PIN-lock state into Android's `FLAG_SECURE`.
///
/// Screenshots, screen recording, and the recents thumbnail are blocked
/// only while the user has turned the app PIN lock on. With the lock off
/// the window is an ordinary one, so the owner can screenshot their own
/// ledger (for support, sharing a balance, …) without a system refusal.
///
/// The native side persists the last value it was told and applies it in
/// `onCreate`, before Dart runs, defaulting to secure on a fresh install
/// until the first [sync] reports the real lock state. That keeps a
/// lock-enabled install from flashing capturable content at startup,
/// while a lock-off install is only blocked for the brief moment before
/// the first sync clears the flag.
class WindowSecurity {
  WindowSecurity._();

  static const MethodChannel _channel = MethodChannel(
    'poolland/window_security',
  );

  static bool? _lastSynced;

  /// The window is secure exactly when the PIN lock is enabled — locked
  /// or unlocked — because the recents thumbnail is captured while the
  /// app is merely backgrounded, not only while the lock screen shows.
  static bool shouldSecure({required bool hasAppLock}) => hasAppLock;

  /// Tell Android whether the PIN lock is currently enabled.
  ///
  /// Fire-and-forget from the caller's point of view: a missing channel
  /// (web, tests, older native shell) must never break the lock flow.
  static Future<void> sync({required bool hasAppLock}) async {
    if (!isAndroidPlatform) return;
    final secure = shouldSecure(hasAppLock: hasAppLock);
    if (_lastSynced == secure) return;
    _lastSynced = secure;
    try {
      await _channel.invokeMethod<void>('setSecure', {'enabled': secure});
    } on MissingPluginException {
      _lastSynced = null;
    } on PlatformException {
      _lastSynced = null;
    }
  }
}
