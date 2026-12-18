import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/app.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/ui/onboarding.dart';
import 'package:poolland/data/store.dart';

/// Startup must never hang indefinitely on non-essential work, and a
/// slow database open must surface a bounded, retryable error instead
/// of an endless spinner — without ever racing a second Hive open
/// against the first or touching stored data.
///
/// Plain real-async tests, plus one widget test that only reads an
/// already-open store: no Hive writes inside testWidgets.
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
        storeOpener: (_) {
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
      storeOpener: (_) async {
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

  test('startup stage is reported and named in the timeout', () async {
    final opening = Completer<LocalStore>();
    final repo = AppRepository(
      storeOpener: (onStage) {
        onStage('box:transactions');
        return opening.future;
      },
      notificationPermissionProbe: () async => true,
      startupTimeout: const Duration(milliseconds: 30),
    );
    addTearDown(repo.dispose);

    expect(repo.startupStage.value, 'starting');
    await expectLater(
      repo.init(),
      throwsA(
        isA<TimeoutException>().having(
          (e) => e.message,
          'message',
          contains('stage: box:transactions'),
        ),
      ),
    );
    expect(repo.startupStage.value, 'box:transactions');
    opening.complete(store);
  });

  test(
    'stage advances synchronously on init even if the opener '
    'never reports, and a forced retry abandons a wedged attempt',
    () async {
      final wedged = Completer<LocalStore>();
      var openCalls = 0;
      final repo = AppRepository(
        storeOpener: (_) {
          openCalls++;
          // First attempt wedges without ever reporting a stage —
          // the 1.7.35 phone screenshot. The forced retry must not
          // join it forever.
          return openCalls == 1 ? wedged.future : Future.value(store);
        },
        notificationPermissionProbe: () async => true,
        startupTimeout: const Duration(seconds: 30),
      );
      addTearDown(repo.dispose);

      expect(repo.startupStageId, 'starting');
      final first = repo.init();
      // Synchronous: no await between init() and this expectation.
      expect(repo.startupStageId, 'init-called');
      expect(repo.startupAttempts, 1);
      first.ignore();

      await repo
          .init(forceNewAttempt: true)
          .timeout(const Duration(seconds: 2));
      expect(repo.isReady, isTrue);
      expect(repo.startupAttempts, 2);
      expect(repo.startupStageId, 'ready');
      expect(openCalls, 2);
    },
  );

  test('boxes open sequentially with stage reports in order', () async {
    final stages = <String>[];
    final reopened = await LocalStore.openAt(
      tmp.path,
      onStage: stages.add,
    );
    // Same box instances as setUp's store; tearDown closes them.
    expect(reopened.customers, same(store.customers));
    expect(stages.first, 'hive-init');
    expect(stages[1], 'box:customers');
    expect(stages, contains('box:meta'));
    expect(stages.last, 'seeding');
    // Every box stage appears exactly once, in declaration order.
    final boxStages = stages.where((s) => s.startsWith('box:')).toList();
    expect(boxStages.length, 11);
    expect(boxStages.toSet().length, 11);
  });

  testWidgets(
    'ready repository leaves loading even if the init future '
    'never completes (1.7.36 screenshot: ready, 254 s)',
    (tester) async {
      final repo = _HangingInitRepository();
      addTearDown(repo.dispose);

      await tester.pumpWidget(VpnLedgerApp(repository: repo));
      await tester.pump();
      // Not ready yet: the diagnostic loading screen is up.
      expect(find.textContaining('ready · attempt'), findsNothing);
      expect(find.byType(OnboardingPage), findsNothing);

      // Data loads and listeners are notified, but the init future
      // itself hangs forever after 'ready'.
      repo.markReadyForTest(store);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(repo.isReady, isTrue);
      // Seeded store may land on onboarding or home; either way the
      // loading screen must be gone.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('attempt'), findsNothing);
    },
  );
}

/// Init future that never completes, whatever the repository
/// state — the wedged-after-ready startup from the phone.
class _HangingInitRepository extends AppRepository {
  _HangingInitRepository()
    : super(notificationPermissionProbe: () async => true);

  @override
  Future<void> init({bool forceNewAttempt = false}) {
    startupAttempts++;
    return Completer<void>().future;
  }
}
