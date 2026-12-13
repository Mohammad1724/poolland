import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Salted hashing for the optional app-lock PIN.
///
/// Scope, so nobody mistakes this for more than it is: the PIN guards the
/// user interface only. The Hive boxes on disk are **not** encrypted, so
/// anyone with root access or a copy of the app's data directory can still
/// read everything. What the lock does buy you is that a borrowed or
/// briefly-unattended phone does not expose bank SMS and customer debts.
///
/// The PIN is never stored in clear text, and a per-install random salt means
/// the handful of obvious PINs (0000, 1234, …) do not produce a recognisable
/// digest in an exported backup.
/// Outcome of one throttled PIN entry attempt.
enum PinAttemptResult {
  /// Correct PIN; the failure count was cleared.
  success,

  /// Wrong PIN, but entry is still allowed.
  wrong,

  /// Too many wrong PINs; entry is refused until the lockout expires.
  /// Also returned for the attempt that trips the lockout.
  lockedOut,
}

class AppLock {
  AppLock._();

  static const int minPinLength = 4;
  static const int maxPinLength = 8;

  static final Random _random = Random.secure();

  /// Hash [pin] with a fresh random salt.
  ///
  /// The salt is kept next to the digest as `salt:digest`; that whole string
  /// is what lands in [AppSettings.pinHash].
  static String hash(String pin) {
    final salt = base64Url.encode(
      List<int>.generate(12, (_) => _random.nextInt(256)),
    );
    return '$salt:${_digest(pin, salt)}';
  }

  /// Does [pin] match a previously stored `salt:digest` value?
  static bool verify(String pin, String? stored) {
    if (stored == null) return false;
    final separator = stored.indexOf(':');
    if (separator <= 0 || separator == stored.length - 1) return false;
    final salt = stored.substring(0, separator);
    final expected = stored.substring(separator + 1);
    return _constantTimeEquals(_digest(pin, salt), expected);
  }

  /// PINs are 4–8 digits. Digits only, so the numeric keypad is enough and
  /// the user is never locked out by a keyboard they cannot reach.
  static bool isValidPin(String pin) =>
      pin.length >= minPinLength &&
      pin.length <= maxPinLength &&
      pin.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  static String _digest(String pin, String salt) =>
      sha256.convert(utf8.encode('poolland:$salt:$pin')).toString();

  /// Wrong PINs tolerated before attempts start being throttled.
  static const int maxFreeFailures = 5;

  /// How long PIN entry stays locked after [failures] consecutive wrong
  /// PINs: free for the first [maxFreeFailures] (a typo, a borrowed
  /// phone handed back), then 30 s doubling per further failure, capped
  /// at 15 minutes. A 4-digit PIN has only 10,000 values, so without
  /// throttling the lock screen is a guessing game that finishes in an
  /// afternoon; with it, exhausting the space takes years. The failure
  /// count is persisted (see LocalStore) so restarting the app does not
  /// reset the throttle.
  static Duration lockoutFor(int failures) {
    if (failures < maxFreeFailures) return Duration.zero;
    final exponent = failures - maxFreeFailures;
    // 30s, 1m, 2m, 4m, 8m, then the 15-minute cap.
    final seconds = exponent >= 5 ? 900 : 30 << exponent;
    return Duration(seconds: seconds);
  }

  /// Compare without leaking, through timing, how many characters matched.
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }
}
