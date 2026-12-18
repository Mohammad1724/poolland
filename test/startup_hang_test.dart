import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Startup must never hang indefinitely on non-essential work, and a
/// slow database open must surface a bounded, retryable error instead
/// of an endless spinner — without ever racing a second Hive open
/// against the first or touching stored data.
///
/// Plain real-async tests only: no Hive writes inside testWidgets.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_startup');
    store = await LocalStore.openAt(tmp.path);
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  test('a wedged notification probe cannot block startup', () async {
    final probe = Completer<bool>();
    final repo = AppRepository(
      store: store,
      notificationPermissionProbe: () => probe.future,
      notificationProbeTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(repo.dispose);

    // Init completes even though the probe never answers.
    await repo.init().timeout(const Duration(seconds: 2));
    expect(repo.isReady, isTrue);

    // And the probe itself is bounded wherever it is awaited.
    expect(await repo.refreshNotificationPermission(), isFalse);
    expect(repo.notificationPermissionGranted, isFalse);
  });

  test(
    'slow store open times out, retry joins the same attempt, '
    'and late completion recovers',
    () async {
      final opening = Completer<LocalStore>();
      var openCalls = 0;
      final repo = AppRepository(
        storeOpener: () {
          openCalls++;
          return opening.future;
        },
        notificationPermissionProbe: () async => true,
        startupTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(repo.dispose);

      // Concurrent waits share one attempt and both time out bounded.
      final first = repo.init();
      final second = repo.init();
      await expectLater(first, throwsA(isA<TimeoutException>()));
      await expectLater(second, throwsA(isA<TimeoutException>()));
      expect(openCalls, 1);
      expect(repo.isReady, isFalse);

      // Retry after the timeout joins the still-pending attempt
      // instead of opening Hive a second time.
      final retry = repo.init();
      expect(openCalls, 1);

      opening.complete(store);
      await retry.timeout(const Duration(seconds: 2));
      expect(repo.isReady, isTrue);
      expect(openCalls, 1);
    },
  );

  test('a failed open does not poison the next retry', () async {
    var openCalls = 0;
    final repo = AppRepository(
      storeOpener: () async {
        openCalls++;
        if (openCalls == 1) throw StateError('disk busy');
        return store;
      },
      notificationPermissionProbe: () async => true,
      startupTimeout: const Duration(seconds: 2),
    );
    addTearDown(repo.dispose);

    await expectLater(repo.init(), throwsStateError);
    expect(repo.isReady, isFalse);

    await repo.init().timeout(const Duration(seconds: 2));
    expect(repo.isReady, isTrue);
    expect(openCalls, 2);
  });
}
