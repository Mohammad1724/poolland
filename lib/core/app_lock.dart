import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'platform_info.dart';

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
/// digest in an exported backup. New hashes use PBKDF2-HMAC-SHA256
/// (`p2:<iterations>:<salt>:<digest>`); the older single salted SHA-256
/// (`salt:digest`) still verifies and is upgraded on the next successful
/// unlock (see [needsRehash]).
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

  /// PBKDF2 rounds for new PIN hashes. A 4-8 digit PIN has a small search
  /// space, so this only multiplies an offline attacker's work; it is kept
  /// low enough that an unlock stays instant on a phone.
  static const int pbkdf2Iterations = 30000;

  static const String _pbkdf2Prefix = 'p2';

  /// Hash [pin] with a fresh random salt (PBKDF2-HMAC-SHA256).
  ///
  /// The scheme, rounds and salt are kept next to the digest as
  /// `p2:<iterations>:<salt>:<digest>`; that whole string is what lands in
  /// [AppSettings.pinHash].
  static String hash(String pin, {int iterations = pbkdf2Iterations}) {
    final salt = base64Url.encode(
      List<int>.generate(16, (_) => _random.nextInt(256)),
    );
    return '$_pbkdf2Prefix:$iterations:$salt:'
        '${_pbkdf2Digest(pin, salt, iterations)}';
  }

  /// Does [pin] match a previously stored hash (current or legacy format)?
  static bool verify(String pin, String? stored) {
    if (stored == null) return false;
    if (stored.startsWith('$_pbkdf2Prefix:')) {
      final parts = stored.split(':');
      if (parts.length != 4) return false;
      final iterations = int.tryParse(parts[1]);
      if (iterations == null || iterations < 1 || iterations > 10000000) {
        return false;
      }
      if (parts[2].isEmpty || parts[3].isEmpty) return false;
      return _constantTimeEquals(
        _pbkdf2Digest(pin, parts[2], iterations),
        parts[3],
      );
    }
    final separator = stored.indexOf(':');
    if (separator <= 0 || separator == stored.length - 1) return false;
    final salt = stored.substring(0, separator);
    final expected = stored.substring(separator + 1);
    return _constantTimeEquals(_digest(pin, salt), expected);
  }

  /// Whether a stored hash uses an older or weaker scheme and should be
  /// replaced (from the PIN the user just entered correctly).
  static bool needsRehash(String? stored) {
    if (stored == null || stored.isEmpty) return false;
    if (!stored.startsWith('$_pbkdf2Prefix:')) return true;
    final parts = stored.split(':');
    final iterations = parts.length == 4 ? int.tryParse(parts[1]) : null;
    return iterations == null || iterations < pbkdf2Iterations;
  }

  /// PINs are 4–8 digits. Digits only, so the numeric keypad is enough and
  /// the user is never locked out by a keyboard they cannot reach.
  static bool isValidPin(String pin) =>
      pin.length >= minPinLength &&
      pin.length <= maxPinLength &&
      pin.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  /// PINs that are among the first anyone would guess: one repeated digit
  /// (0000), a straight run up or down (1234, 9876), a repeated pair or
  /// triple (1212, 123123) or a well-known keypad pattern (2580). New PINs
  /// must not be trivial; an existing one keeps working.
  static bool isTrivialPin(String pin) {
    if (!isValidPin(pin)) return false;
    final d = pin.codeUnits.map((c) => c - 0x30).toList();
    if (d.every((x) => x == d.first)) return true;
    var up = true;
    var down = true;
    for (var i = 1; i < d.length; i++) {
      if (d[i] != d[i - 1] + 1) up = false;
      if (d[i] != d[i - 1] - 1) down = false;
    }
    if (up || down) return true;
    for (final unit in [2, 3, 4]) {
      if (pin.length > unit && pin.length % unit == 0) {
        final head = pin.substring(0, unit);
        if (head * (pin.length ~/ unit) == pin) return true;
      }
    }
    const common = {'2580', '0852', '1122', '1004', '2000', '6969', '1342'};
    return common.contains(pin);
  }

  static String _digest(String pin, String salt) =>
      sha256.convert(utf8.encode('poolland:$salt:$pin')).toString();

  /// PBKDF2-HMAC-SHA256 (RFC 2898), 32-byte output, hex encoded.
  static String _pbkdf2Digest(String pin, String salt, int iterations) {
    final hmac = Hmac(sha256, utf8.encode('poolland:$pin'));
    final block = Uint8List.fromList([...utf8.encode(salt), 0, 0, 0, 1]);
    var u = hmac.convert(block).bytes;
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmac.convert(u).bytes;
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    final out = StringBuffer();
    for (final b in t) {
      out.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  /// Wrong PINs tolerated before attempts start being throttled.
  static const int maxFreeFailures = 5;

  /// Longest lockout [lockoutFor] ever imposes. A stored lockout longer
  /// than this can only come from a moved wall clock or corrupt state,
  /// and is clamped to this bound so it can never lock the owner out
  /// for longer than one maximum lockout.
  static const Duration maxLockout = Duration(minutes: 15);

  /// How long PIN entry stays locked after [failures] consecutive wrong
  /// PINs: free for the first [maxFreeFailures] (a typo, a borrowed
  /// phone handed back), then 30 s doubling per further failure, capped
  /// at [maxLockout]. A 4-digit PIN has only 10,000 values, so without
  /// throttling the lock screen is a guessing game that finishes in an
  /// afternoon; with it, exhausting the space takes years. The failure
  /// count is persisted (see LocalStore) so restarting the app does not
  /// reset the throttle.
  static Duration lockoutFor(int failures) {
    if (failures < maxFreeFailures) return Duration.zero;
    final exponent = failures - maxFreeFailures;
    // 30s, 1m, 2m, 4m, 8m, then the 15-minute cap.
    final seconds = exponent >= 5 ? maxLockout.inSeconds : 30 << exponent;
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

/// A clock that does not follow the wall clock, for the PIN throttle.
///
/// On Android this is `SystemClock.elapsedRealtime()` (milliseconds since
/// boot, unaffected by the user changing the date/time). Elsewhere, and
/// whenever the platform call fails, there is no device value and callers
/// fall back to an in-process [Stopwatch].
class MonotonicClock {
  MonotonicClock._();

  static const MethodChannel _channel = MethodChannel('poolland/clock');

  /// Milliseconds since device boot, or null when unavailable.
  static Future<int?> deviceElapsedMs() async {
    if (!isAndroidPlatform) return null;
    try {
      final value = await _channel
          .invokeMethod<int>('elapsedRealtime')
          .timeout(const Duration(seconds: 2));
      return (value == null || value < 0) ? null : value;
    } catch (_) {
      return null;
    }
  }
}
