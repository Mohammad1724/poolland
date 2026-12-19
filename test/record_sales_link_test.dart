import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/record_sales.dart';
import 'package:poolland/core/record_sales_link.dart';

/// `poolland://record-sales` arrives from any app on the device (the
/// intent filter is BROWSABLE), so everything that crosses the native
/// channel is untrusted. These tests drive the Dart side of the channel
/// exactly as MainActivity would, plus parser edge cases the contract
/// tests in record_sales_test.dart do not cover.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('poolland/record_sales');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();

  /// Native -> Dart call, as MainActivity.onNewIntent sends it.
  Future<void> nativeCall(String method, Object? arguments) async {
    final completer = Completer<void>();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (_) => completer.complete(),
    );
    await completer.future;
  }

  late List<MethodCall> dartToNative;
  Object? Function(MethodCall call)? nativeAnswer;

  setUp(() {
    RecordSalesLinkSource.debugSupportedOverride = true;
    recordSalesLinks.resetForTest();
    dartToNative = [];
    nativeAnswer = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      dartToNative.add(call);
      return nativeAnswer?.call(call);
    });
  });

  tearDown(() {
    recordSalesLinks.resetForTest();
    RecordSalesLinkSource.debugSupportedOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  String validLink() {
    final payload = base64Url
        .encode(
          utf8.encode(
            jsonEncode([
              {
                'event_id': 'evt-1',
                'kind': 'purchase',
                'username': 'ali_vpn',
                'template_id': 7,
                'template_name': 'Gold 50',
                'volume_gb': 50,
                'duration_days': 30,
                'expiry_epoch_ms': null,
              },
            ]),
          ),
        )
        .replaceAll('=', '');
    return 'poolland://record-sales?v=1&events=$payload';
  }

  group('native channel (untrusted input)', () {
    test('a warm link is delivered once and acked', () async {
      recordSalesLinks.initialize();
      final received = <String>[];
      final sub = recordSalesLinks.links.listen(received.add);
      final link = validLink();

      await nativeCall('recordSalesLink', link);
      await pumpEventQueue();

      expect(received, [link]);
      expect(dartToNative.map((c) => c.method), ['ackRecordSalesLink']);
      expect(dartToNative.single.arguments, link);
      await sub.cancel();
    });

    test('unknown methods, non-string and empty arguments are ignored', () async {
      recordSalesLinks.initialize();
      final received = <String>[];
      final sub = recordSalesLinks.links.listen(received.add);

      await nativeCall('somethingElse', validLink());
      await nativeCall('recordSalesLink', null);
      await nativeCall('recordSalesLink', 42);
      await nativeCall('recordSalesLink', <String>['poolland://record-sales']);
      await nativeCall('recordSalesLink', <String, Object?>{'uri': 'x'});
      await nativeCall('recordSalesLink', '');
      await pumpEventQueue();

      expect(received, isEmpty);
      expect(dartToNative, isEmpty, reason: 'nothing ignored may be acked');
      expect(recordSalesLinks.takeBufferedLinks(), isEmpty);
      await sub.cancel();
    });

    test('hostile strings pass through untouched; the parser refuses them',
        () async {
      recordSalesLinks.initialize();
      final received = <String>[];
      final sub = recordSalesLinks.links.listen(received.add);
      final hostile = [
        'poolland://record-sales?v=1&events=${'A' * 200000}',
        'poolland://record-sales?v=1&events=%zz',
        'javascript:alert(1)',
        'poolland://record-sales\u0000?v=1',
      ];
      for (final uri in hostile) {
        await nativeCall('recordSalesLink', uri);
      }
      await pumpEventQueue();

      // The transport neither drops nor rewrites: parsing is one place.
      expect(received, hostile);
      for (final uri in received) {
        expect(RecordSalesLink.parse(uri).isOk, isFalse, reason: uri);
      }
      await sub.cancel();
    });

    test('a failing ack never throws back into the channel', () async {
      recordSalesLinks.initialize();
      final received = <String>[];
      final sub = recordSalesLinks.links.listen(received.add);

      nativeAnswer = (_) => throw PlatformException(code: 'gone');
      await nativeCall('recordSalesLink', 'poolland://record-sales?a');
      messenger.setMockMethodCallHandler(channel, null); // MissingPlugin
      await nativeCall('recordSalesLink', 'poolland://record-sales?b');
      await pumpEventQueue();

      expect(received, [
        'poolland://record-sales?a',
        'poolland://record-sales?b',
      ]);
      await sub.cancel();
    });

    test('links before anyone listens are buffered once each', () async {
      recordSalesLinks.initialize();
      await nativeCall('recordSalesLink', 'poolland://record-sales?a');
      await nativeCall('recordSalesLink', 'poolland://record-sales?a');
      await nativeCall('recordSalesLink', 'poolland://record-sales?b');
      await pumpEventQueue();

      expect(recordSalesLinks.takeBufferedLinks(), [
        'poolland://record-sales?a',
        'poolland://record-sales?b',
      ]);
      expect(recordSalesLinks.takeBufferedLinks(), isEmpty);
    });

    test('initialize is idempotent and a no-op off Android', () async {
      RecordSalesLinkSource.debugSupportedOverride = false;
      recordSalesLinks.initialize();
      await nativeCall('recordSalesLink', 'poolland://record-sales?a');
      await pumpEventQueue();
      expect(recordSalesLinks.takeBufferedLinks(), isEmpty);

      RecordSalesLinkSource.debugSupportedOverride = true;
      recordSalesLinks.initialize();
      recordSalesLinks.initialize();
      await nativeCall('recordSalesLink', 'poolland://record-sales?a');
      await pumpEventQueue();
      expect(recordSalesLinks.takeBufferedLinks(), [
        'poolland://record-sales?a',
      ]);
    });
  });

  group('cold link (takePendingLink)', () {
    test('returns the launch link and asks the right method', () async {
      final link = validLink();
      nativeAnswer = (_) => link;
      expect(await recordSalesLinks.takePendingLink(), link);
      expect(dartToNative.single.method, 'takePendingRecordSalesLink');
    });

    test('null, empty, and errors all mean "no link"', () async {
      nativeAnswer = (_) => null;
      expect(await recordSalesLinks.takePendingLink(), isNull);
      nativeAnswer = (_) => '';
      expect(await recordSalesLinks.takePendingLink(), isNull);
      nativeAnswer = (_) => throw PlatformException(code: 'boom');
      expect(await recordSalesLinks.takePendingLink(), isNull);
      messenger.setMockMethodCallHandler(channel, null);
      expect(await recordSalesLinks.takePendingLink(), isNull);
    });

    test('off Android it never touches the channel', () async {
      RecordSalesLinkSource.debugSupportedOverride = false;
      nativeAnswer = (_) => validLink();
      expect(await recordSalesLinks.takePendingLink(), isNull);
      expect(dartToNative, isEmpty);
    });
  });

  group('parser edge cases for untrusted links', () {
    test('a valid link survives surrounding whitespace', () {
      expect(RecordSalesLink.parse('  ${validLink()}\n').isOk, isTrue);
    });

    test('user info, port, and bad percent-encoding are refused', () {
      final payload = validLink().split('events=').last;
      for (final bad in [
        'poolland://evil@record-sales?v=1&events=$payload',
        'poolland://record-sales:8080?v=1&events=$payload',
        'poolland://record-sales?v=1&events=%zz',
        'poolland://record-sales?v=%E0%A4&events=$payload',
        'POOLLAND://RECORD-SALES?v=1&events=${'!' * 10}',
      ]) {
        expect(
          RecordSalesLink.parse(bad).isOk,
          isFalse,
          reason: bad,
        );
      }
    });

    test('a payload over the limit inside a short-enough URI is tooLarge', () {
      final payload = 'A' * (RecordSalesLink.maxPayloadLength + 4);
      final uri = 'poolland://record-sales?v=1&events=$payload';
      expect(uri.length, lessThanOrEqualTo(RecordSalesLink.maxUriLength));
      expect(
        RecordSalesLink.parse(uri).error,
        RecordSalesParseError.tooLarge,
      );
    });

    test('deep nesting is refused without recursing (no stack overflow)', () {
      final json = '${'[' * 20000}${']' * 20000}';
      final payload = base64Url.encode(utf8.encode(json)).replaceAll('=', '');
      if (payload.length > RecordSalesLink.maxPayloadLength) {
        // Still refused, just by size.
        expect(
          RecordSalesLink.parse(
            'poolland://record-sales?v=1&events=$payload',
          ).isOk,
          isFalse,
        );
        return;
      }
      expect(
        RecordSalesLink.parse('poolland://record-sales?v=1&events=$payload')
            .error,
        RecordSalesParseError.invalid,
      );
    });

    test('brackets inside strings do not count as nesting', () {
      final events = jsonEncode([
        {
          'event_id': 'evt-[[[[[[[[[[[[',
          'kind': 'renewal',
          'username': 'u{{{{{{{{{{',
          'template_id': null,
          'template_name': ']]]]"\\"',
          'volume_gb': null,
          'duration_days': null,
          'expiry_epoch_ms': null,
        },
      ]);
      final payload = base64Url.encode(utf8.encode(events)).replaceAll('=', '');
      expect(
        RecordSalesLink.parse('poolland://record-sales?v=1&events=$payload')
            .isOk,
        isTrue,
      );
    });

    test('events that are not objects refuse the whole batch', () {
      for (final events in [
        [1],
        ['evt-1'],
        [null],
        [<Object?>[]],
      ]) {
        final payload =
            base64Url.encode(utf8.encode(jsonEncode(events))).replaceAll('=', '');
        expect(
          RecordSalesLink.parse('poolland://record-sales?v=1&events=$payload')
              .error,
          RecordSalesParseError.invalid,
          reason: '$events',
        );
      }
    });
  });
}
