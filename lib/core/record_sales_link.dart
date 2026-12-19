import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'platform_info.dart';

/// Android delivery of `poolland://record-sales` links.
///
/// Mirrors the bank-SMS notification plumbing: no plugin, one method
/// channel owned by MainActivity. A warm link (app already running,
/// `singleTop` so `onNewIntent` fires) is pushed to Dart and acked so
/// the Activity drops the intent; a cold link stays on the launch
/// intent until Dart takes it after the repository is ready. Links
/// that arrive before anyone listens are buffered, never dropped.
///
/// Only the URI string crosses the channel. Parsing, deduplication,
/// the PIN gate, and every recording decision stay in Dart.
class RecordSalesLinkSource {
  const RecordSalesLinkSource();

  static const MethodChannel _channel = MethodChannel('poolland/record_sales');
  static final StreamController<String> _links =
      StreamController<String>.broadcast();
  static final List<String> _bufferedLinks = [];
  static bool _handlerRegistered = false;

  /// Tests only: pretend to be (or not be) on Android so the channel
  /// handler and the cold-link path can be exercised off-device.
  @visibleForTesting
  static bool? debugSupportedOverride;

  bool get supported => debugSupportedOverride ?? isAndroidPlatform;

  Stream<String> get links => _links.stream;

  /// Install the native warm-link handler before the first frame.
  void initialize() {
    if (!supported || _handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'recordSalesLink' || call.arguments is! String) {
        return;
      }
      final uri = call.arguments as String;
      if (uri.isEmpty) return;
      _deliver(uri);
      // The Activity keeps the intent until this ack, so a link that
      // races startup can still be recovered by takePendingLink.
      // Deduplication by event id makes a double delivery harmless.
      try {
        await _channel.invokeMethod<void>('ackRecordSalesLink', uri);
      } on MissingPluginException {
        // The pending intent remains as the startup fallback.
      } on PlatformException {
        // A duplicate delivery is filtered by event id downstream.
      }
    });
  }

  void _deliver(String uri) {
    if (_links.hasListener) {
      _links.add(uri);
    } else if (!_bufferedLinks.contains(uri)) {
      _bufferedLinks.add(uri);
      _links.add(uri);
    }
  }

  /// Links delivered before the app subscribed to [links].
  List<String> takeBufferedLinks() {
    final pending = List<String>.of(_bufferedLinks);
    _bufferedLinks.clear();
    return pending;
  }

  /// Take the launch-intent link when Android cold-started the app.
  /// The Activity clears the intent as it hands the link over, so the
  /// same cold link is never delivered twice by this path.
  Future<String?> takePendingLink() async {
    if (!supported) return null;
    try {
      final uri = await _channel.invokeMethod<String>(
        'takePendingRecordSalesLink',
      );
      return (uri == null || uri.isEmpty) ? null : uri;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Feed a link exactly as the native side would. Tests only: the
  /// queue, PIN gate, and coordinator behaviour under test are the
  /// real ones; only Android's intent delivery is substituted.
  @visibleForTesting
  void injectLinkForTest(String uri) => _deliver(uri);

  /// Tests only: forget buffered links and the installed handler.
  @visibleForTesting
  void resetForTest() {
    _bufferedLinks.clear();
    if (_handlerRegistered) _channel.setMethodCallHandler(null);
    _handlerRegistered = false;
  }
}

const RecordSalesLinkSource recordSalesLinks = RecordSalesLinkSource();
