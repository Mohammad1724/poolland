import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The bank-SMS arrival notification is built natively, before Dart
/// runs, so its text lives in Android resources and the receiver.
/// It must stay short Persian even on an English-locale phone (the
/// app itself is Persian-first), and the lock-screen version must
/// never carry the amount.
void main() {
  test('default notification strings are short Persian, not English', () {
    final strings = File(
      'android/app/src/main/res/values/strings.xml',
    ).readAsStringSync();
    expect(strings, contains('تراکنش بانکی تازه'));
    expect(strings, contains('برای ثبت بزن'));
    expect(strings, isNot(contains('New bank SMS')));
    expect(strings, isNot(contains('Tap to review')));
  });

  test('receiver component is re-asserted on app start', () {
    final receiver = File(
      'android/app/src/main/kotlin/com/poolland/app/SmsReceivedReceiver.kt',
    ).readAsStringSync();
    final activity = File(
      'android/app/src/main/kotlin/com/poolland/app/MainActivity.kt',
    ).readAsStringSync();
    // Manifest disables the component; if its runtime state is reset
    // while the opt-in preference stays on, the switch shows enabled
    // but nothing arrives. Startup must heal the drift.
    expect(receiver, contains('fun reassert(context: Context)'));
    expect(activity, contains('SmsArrivalPreferences.reassert(this)'));
  });

  test('receiver rejects telecom package notices and matches Blu exactly',
      () {
    final receiver = File(
      'android/app/src/main/kotlin/com/poolland/app/SmsReceivedReceiver.kt',
    ).readAsStringSync();
    // Both native paths (arrival notification and inbox filter) reject
    // operator package notices before any bank-hint matching.
    expect(receiver, contains('fun isTelecomPackageNotice'));
    expect(receiver, contains('"HAMRAH"'));
    expect(receiver, contains('بسته اینترنت'));
    expect(
      'if (isTelecomPackageNotice(address, body)) return false'
          .allMatches(receiver)
          .length,
      2,
    );
    // Full phone-shaped senders (Blu) match exactly, not by substring.
    expect(receiver, contains('nationalDigits(address)'));
  });

  test('receiver keeps the amount out of the public version', () {
    final receiver = File(
      'android/app/src/main/kotlin/com/poolland/app/SmsReceivedReceiver.kt',
    ).readAsStringSync();
    expect(receiver, contains('R.string.sms_arrival_body'));
    // The public (lock-screen) builder uses only the generic text.
    final publicStart = receiver.indexOf('val publicVersion');
    final publicEnd = receiver.indexOf('val notification =', publicStart);
    expect(publicStart, greaterThanOrEqualTo(0));
    expect(publicEnd, greaterThan(publicStart));
    final publicBlock = receiver.substring(publicStart, publicEnd);
    expect(publicBlock, isNot(contains('amount')));
    expect(publicBlock, isNot(contains('privateTitle')));
  });
}
