import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:poolland/core/biometrics.dart';

/// core/biometrics.dart is a convenience on top of the PIN: every odd
/// platform answer must degrade to "no biometrics" / "use the PIN",
/// never to an exception or a false unlock.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeLocalAuth platform;

  setUp(() {
    platform = _FakeLocalAuth();
    LocalAuthPlatform.instance = platform;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  group('isAvailable', () {
    test('needs a supported device and at least one enrolled biometric',
        () async {
      platform.deviceSupported = true;
      platform.enrolled = [BiometricType.strong];
      expect(await Biometrics.isAvailable(), isTrue);

      platform.enrolled = [];
      expect(await Biometrics.isAvailable(), isFalse,
          reason: 'sensor present but nothing enrolled');

      platform.deviceSupported = false;
      platform.enrolled = [BiometricType.fingerprint];
      expect(await Biometrics.isAvailable(), isFalse);
    });

    test('plugin errors mean "not available", not a crash', () async {
      platform.throwOnQuery = true;
      expect(await Biometrics.isAvailable(), isFalse);
    });

    test('only Android is supported; other platforms never call the plugin',
        () async {
      for (final p in [
        TargetPlatform.iOS,
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = p;
        expect(Biometrics.supportedPlatform, isFalse, reason: '$p');
        expect(await Biometrics.isAvailable(), isFalse, reason: '$p');
        expect(await Biometrics.prompt(), BiometricOutcome.failed,
            reason: '$p');
      }
      expect(platform.calls, isEmpty);
    });
  });

  group('prompt', () {
    test('success only when the platform says true', () async {
      platform.authResult = true;
      expect(await Biometrics.prompt(), BiometricOutcome.success);
      platform.authResult = false;
      expect(await Biometrics.prompt(), BiometricOutcome.failed);
    });

    test('asks for biometrics only, with Android messages', () async {
      await Biometrics.prompt();
      expect(platform.lastOptions!.biometricOnly, isTrue,
          reason: 'the app has its own PIN; no device-credential fallback');
      expect(platform.lastReason, isNotEmpty);
      expect(platform.lastMessages!.whereType<AndroidAuthMessages>(),
          hasLength(1));
    });

    test('cancel-like errors map to canceled (user goes to the PIN)',
        () async {
      for (final code in [
        LocalAuthExceptionCode.userCanceled,
        LocalAuthExceptionCode.systemCanceled,
        LocalAuthExceptionCode.timeout,
        LocalAuthExceptionCode.authInProgress,
      ]) {
        platform.authError = LocalAuthException(code: code);
        expect(await Biometrics.prompt(), BiometricOutcome.canceled,
            reason: '$code');
      }
    });

    test('every other error, and unexpected exceptions, are failed', () async {
      for (final code in LocalAuthExceptionCode.values.where(
        (c) => !{
          LocalAuthExceptionCode.userCanceled,
          LocalAuthExceptionCode.systemCanceled,
          LocalAuthExceptionCode.timeout,
          LocalAuthExceptionCode.authInProgress,
        }.contains(c),
      )) {
        platform.authError = LocalAuthException(code: code);
        expect(await Biometrics.prompt(), BiometricOutcome.failed,
            reason: '$code');
      }
      platform.authError = StateError('plugin exploded');
      expect(await Biometrics.prompt(), BiometricOutcome.failed);
    });
  });
}

class _FakeLocalAuth extends LocalAuthPlatform {
  bool deviceSupported = true;
  List<BiometricType> enrolled = [BiometricType.fingerprint];
  bool throwOnQuery = false;
  bool authResult = true;
  Object? authError;

  final List<String> calls = [];
  String? lastReason;
  Iterable<AuthMessages>? lastMessages;
  AuthenticationOptions? lastOptions;

  @override
  Future<bool> isDeviceSupported() async {
    calls.add('isDeviceSupported');
    if (throwOnQuery) throw StateError('no plugin');
    return deviceSupported;
  }

  @override
  Future<bool> deviceSupportsBiometrics() async {
    calls.add('deviceSupportsBiometrics');
    if (throwOnQuery) throw StateError('no plugin');
    return deviceSupported;
  }

  @override
  Future<List<BiometricType>> getEnrolledBiometrics() async {
    calls.add('getEnrolledBiometrics');
    if (throwOnQuery) throw StateError('no plugin');
    return enrolled;
  }

  @override
  Future<bool> authenticate({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    AuthenticationOptions options = const AuthenticationOptions(),
  }) async {
    calls.add('authenticate');
    lastReason = localizedReason;
    lastMessages = authMessages;
    lastOptions = options;
    final error = authError;
    if (error != null) throw error;
    return authResult;
  }
}
