import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/app_task_return.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/record_sales.dart';
import 'package:poolland/core/record_sales_controller.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/lock/lock_screen.dart';
import 'package:poolland/ui/record_sales_coordinator.dart';
import 'package:poolland/ui/record_sales_queue_page.dart';
import 'package:poolland/ui/theme.dart';

/// The poolland://record-sales contract: parsing, matching, the
/// confirmation queue, deduplication, and the save path through the
/// ordinary sale form.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, Object?> eventJson({
    String eventId = 'evt-1',
    String kind = 'purchase',
    String username = 'ali_vpn',
    Object? templateId = 7,
    String templateName = 'Gold 50',
    Object? volumeGb = 50,
    Object? durationDays = 30,
    Object? expiryEpochMs,
  }) => {
    'event_id': eventId,
    'kind': kind,
    'username': username,
    'template_id': templateId,
    'template_name': templateName,
    'volume_gb': volumeGb,
    'duration_days': durationDays,
    'expiry_epoch_ms': expiryEpochMs,
  };

  String linkFor(Object? payload, {String version = '1'}) {
    final encoded = base64Url
        .encode(utf8.encode(jsonEncode(payload)))
        .replaceAll('=', '');
    return 'poolland://record-sales?v=$version&events=$encoded';
  }

  String linkOf(List<Map<String, Object?>> events) => linkFor(events);

  // Records scheduled returns instead of performing them, so the
  // queue's step-back timing is asserted without a platform.
  // (A plain class, not a widget: no Hive writes in FakeAsync.)
  ReturnToPreviousAppScheduler fakeScheduler(
    List<Duration> delays, {
    List<void Function()?>? firedCallbacks,
  }) {
    return _FakeReturnScheduler(delays, firedCallbacks);
  }

  group('RecordSalesLink.parse', () {
    test('parses a purchase and a renewal with nullables', () {
      final expiry = DateTime(2027, 2, 1, 23, 59).millisecondsSinceEpoch;
      final result = RecordSalesLink.parse(
        linkOf([
          eventJson(expiryEpochMs: expiry),
          eventJson(
            eventId: 'evt-2',
            kind: 'renewal',
            username: 'sara',
            templateId: null,
            templateName: '',
            volumeGb: null,
            durationDays: null,
            expiryEpochMs: null,
          ),
        ]),
      );
      expect(result.isOk, isTrue);
      expect(result.events, hasLength(2));
      final first = result.events.first;
      expect(first.kind, RecordSaleKind.purchase);
      expect(first.username, 'ali_vpn');
      expect(first.templateId, 7);
      expect(first.volumeGb, 50);
      expect(first.durationDays, 30);
      expect(first.expiryDate, DateTime(2027, 2, 1));
      final second = result.events[1];
      expect(second.kind, RecordSaleKind.renewal);
      expect(second.templateId, isNull);
      expect(second.volumeGb, isNull);
      expect(second.durationDays, isNull);
      expect(second.expiryEpochMs, isNull);
    });

    test('accepts padded base64url and integral doubles', () {
      final payload = base64Url.encode(
        utf8.encode(jsonEncode([eventJson(templateId: 7.0, volumeGb: 12.5)])),
      );
      final result = RecordSalesLink.parse(
        'poolland://record-sales?v=1&events=$payload',
      );
      expect(result.isOk, isTrue);
      expect(result.events.single.templateId, 7);
      expect(result.events.single.volumeGb, 12.5);
    });

    test('panel-style zeros normalise to null', () {
      final result = RecordSalesLink.parse(
        linkOf([eventJson(volumeGb: 0, durationDays: 0, expiryEpochMs: 0)]),
      );
      expect(result.isOk, isTrue);
      expect(result.events.single.volumeGb, isNull);
      expect(result.events.single.durationDays, isNull);
      expect(result.events.single.expiryEpochMs, isNull);
    });

    test('extra event keys are ignored, missing keys refuse the batch', () {
      final withExtra = eventJson()..['future_field'] = true;
      expect(RecordSalesLink.parse(linkOf([withExtra])).isOk, isTrue);

      final missing = eventJson()..remove('volume_gb');
      final result = RecordSalesLink.parse(linkOf([eventJson(), missing]));
      expect(result.error, RecordSalesParseError.invalid);
      expect(result.events, isEmpty, reason: 'the batch is atomic');
    });

    test('duplicate ids in one payload keep the first', () {
      final result = RecordSalesLink.parse(
        linkOf([eventJson(username: 'first'), eventJson(username: 'second')]),
      );
      expect(result.isOk, isTrue);
      expect(result.events.single.username, 'first');
      expect(result.duplicateIdsInPayload, 1);
    });

    test('refuses wrong scheme, host, version, and shape', () {
      final good = linkOf([eventJson()]);
      final payload = good.split('events=').last;
      for (final bad in [
        'https://record-sales?v=1&events=$payload',
        'poolland://other?v=1&events=$payload',
        'poolland://record-sales?v=2&events=$payload',
        'poolland://record-sales?events=$payload',
        'poolland://record-sales?v=1',
        'poolland://record-sales?v=1&v=1&events=$payload',
        'poolland://record-sales?v=1&events=$payload&events=$payload',
        'poolland://record-sales/path?v=1&events=$payload',
        '$good#fragment',
        'not a uri at all',
        '',
      ]) {
        expect(
          RecordSalesLink.parse(bad).error,
          RecordSalesParseError.invalid,
          reason: bad,
        );
      }
    });

    test('refuses malformed payloads', () {
      for (final payload in [
        '!!!',
        'abcde', // length % 4 == 1
        'ab+cd/ef', // standard base64 alphabet is not the contract
        base64Url.encode(utf8.encode('not json')),
        base64Url.encode(utf8.encode('{"event_id":"x"}')),
        base64Url.encode([0xff, 0xfe, 0xfd]), // not UTF-8
        base64Url.encode(utf8.encode('[[[[[[[[[[]]]]]]]]]]')),
      ]) {
        expect(
          RecordSalesLink.parse('poolland://record-sales?v=1&events=$payload')
              .error,
          RecordSalesParseError.invalid,
          reason: payload,
        );
      }
    });

    test('empty, oversized, and too-many are distinct refusals', () {
      expect(
        RecordSalesLink.parse(linkFor(const [])).error,
        RecordSalesParseError.empty,
      );
      expect(
        RecordSalesLink.parse(
          linkOf([for (var i = 0; i < 51; i++) eventJson(eventId: 'evt-$i')]),
        ).error,
        RecordSalesParseError.tooManyEvents,
      );
      expect(
        RecordSalesLink.parse(
          linkOf([for (var i = 0; i < 50; i++) eventJson(eventId: 'evt-$i')]),
        ).isOk,
        isTrue,
      );
      final huge = 'a' * (RecordSalesLink.maxUriLength + 1);
      expect(
        RecordSalesLink.parse('poolland://record-sales?v=1&events=$huge').error,
        RecordSalesParseError.tooLarge,
      );
    });

    test('refuses out-of-schema event values', () {
      final badEvents = <Map<String, Object?>>[
        eventJson(eventId: ''),
        eventJson(eventId: 'x' * 129),
        eventJson(kind: 'refund'),
        eventJson(username: '   '),
        eventJson(username: 'ali\nvpn'),
        eventJson(templateId: -1),
        eventJson(templateId: 1.5),
        eventJson(templateName: 'x' * 257),
        eventJson(volumeGb: -5),
        eventJson(volumeGb: 100001),
        eventJson(volumeGb: '50'),
        eventJson(durationDays: -30),
        eventJson(durationDays: 3651),
        // Seconds sent as milliseconds: lands in 1970, a unit error.
        eventJson(expiryEpochMs: 1798761600),
        eventJson(expiryEpochMs: 4102444800001),
      ];
      for (final bad in badEvents) {
        expect(
          RecordSalesLink.parse(linkOf([bad])).error,
          RecordSalesParseError.invalid,
          reason: '$bad',
        );
      }
    });
  });

  group('event dates', () {
    final today = DateTime(2026, 12, 17);

    RecordSaleEvent event({int? duration, int? expiryMs}) => RecordSaleEvent(
      eventId: 'e',
      kind: RecordSaleKind.purchase,
      username: 'u',
      durationDays: duration,
      expiryEpochMs: expiryMs,
    );

    test('expiry wins over duration', () {
      final e = event(
        duration: 30,
        expiryMs: DateTime(2027, 1, 20, 12).millisecondsSinceEpoch,
      );
      expect(e.endDateFor(today), DateTime(2027, 1, 20));
    });

    test('an expiry at midnight leaves the previous day as the last', () {
      final e = event(expiryMs: DateTime(2027, 1, 16).millisecondsSinceEpoch);
      expect(e.endDateFor(today), DateTime(2027, 1, 15));
      expect(e.effectiveDurationDays(today), 30);
    });

    test('duration is inclusive days from today', () {
      expect(event(duration: 30).endDateFor(today), DateTime(2027, 1, 15));
      expect(event(duration: 1).endDateFor(today), today);
    });

    test('effective duration falls back to the expiry span', () {
      // A panel user made now for 30 days expires now + 30 days.
      final e = event(
        expiryMs: DateTime(2027, 1, 16, 14).millisecondsSinceEpoch,
      );
      expect(e.effectiveDurationDays(today), 30);
      final past = event(
        expiryMs: DateTime(2026, 12, 1).millisecondsSinceEpoch,
      );
      expect(past.effectiveDurationDays(today), isNull);
      expect(event().effectiveDurationDays(today), isNull);
    });
  });

  group('matching', () {
    Customer customer(
      String id,
      String name, {
      String telegram = '',
      bool archived = false,
    }) => Customer(
      id: id,
      name: name,
      telegram: telegram,
      archived: archived,
      createdAt: DateTime(2026),
    );

    RecordSaleEvent forUser(String username) => RecordSaleEvent(
      eventId: 'e',
      kind: RecordSaleKind.purchase,
      username: username,
    );

    test('normalisation folds case, @, Arabic letters, digits, ZWNJ', () {
      expect(normalizeRecordSaleUsername(' @Ali_VPN '), 'ali_vpn');
      expect(normalizeRecordSaleUsername('علي كريمي'), 'علی کریمی');
      expect(normalizeRecordSaleUsername('user۱۲۳'), 'user123');
      expect(normalizeRecordSaleUsername('a‌b  c'), 'a b c');
    });

    test('unique by name, by telegram, and by both at once', () {
      final byName = matchRecordSaleCustomer(forUser('ALI'), [
        customer('1', 'ali'),
        customer('2', 'sara'),
      ]);
      expect(byName.kind, RecordSaleCustomerMatchKind.unique);
      expect(byName.customer!.id, '1');

      final byTelegram = matchRecordSaleCustomer(forUser('ali_vpn'), [
        customer('1', 'علی', telegram: '@Ali_VPN'),
      ]);
      expect(byTelegram.kind, RecordSaleCustomerMatchKind.unique);

      final both = matchRecordSaleCustomer(forUser('ali'), [
        customer('1', 'ali', telegram: '@ali'),
      ]);
      expect(both.kind, RecordSaleCustomerMatchKind.unique);
    });

    test('ambiguous, missing, and archived-only are distinct', () {
      final ambiguous = matchRecordSaleCustomer(forUser('ali'), [
        customer('1', 'ali'),
        customer('2', 'رضا', telegram: '@ali'),
      ]);
      expect(ambiguous.kind, RecordSaleCustomerMatchKind.ambiguous);
      expect(ambiguous.customer, isNull);
      expect(ambiguous.matches, hasLength(2));

      expect(
        matchRecordSaleCustomer(forUser('ali'), [customer('1', 'sara')]).kind,
        RecordSaleCustomerMatchKind.missing,
      );

      final archived = matchRecordSaleCustomer(forUser('ali'), [
        customer('1', 'ali', archived: true),
      ]);
      expect(archived.kind, RecordSaleCustomerMatchKind.archivedOnly);
      expect(archived.customer!.id, '1');

      // An active match beats an archived one.
      final activeWins = matchRecordSaleCustomer(forUser('ali'), [
        customer('1', 'ali', archived: true),
        customer('2', 'ali'),
      ]);
      expect(activeWins.kind, RecordSaleCustomerMatchKind.unique);
      expect(activeWins.customer!.id, '2');
    });

    Plan plan(
      String id,
      String name, {
      double? volume,
      int durationValue = 1,
      PlanDurationUnit unit = PlanDurationUnit.month,
      bool archived = false,
    }) => Plan(
      id: id,
      name: name,
      price: 100,
      dataLimitGb: volume,
      durationValue: durationValue,
      durationUnit: unit,
      archived: archived,
    );

    RecordSaleEvent forTemplate({double? volume, int? duration, int? expiry}) =>
        RecordSaleEvent(
          eventId: 'e',
          kind: RecordSaleKind.purchase,
          username: 'u',
          volumeGb: volume,
          durationDays: duration,
          expiryEpochMs: expiry,
        );

    final today = DateTime(2026, 12, 17);

    test('plan matches exact volume + duration only when unique', () {
      final plans = [
        plan('a', 'Gold', volume: 50),
        plan('b', 'Silver', volume: 20),
        plan('c', 'Gold 3m', volume: 50, durationValue: 3),
      ];
      final match = matchRecordSalePlan(
        forTemplate(volume: 50, duration: 30),
        plans,
        today: today,
      );
      expect(match.plan!.id, 'a');
      expect(match.candidateCount, 1);

      final none = matchRecordSalePlan(
        forTemplate(volume: 60, duration: 30),
        plans,
        today: today,
      );
      expect(none.plan, isNull);
      expect(none.candidateCount, 0);

      final ambiguous = matchRecordSalePlan(
        forTemplate(volume: 50, duration: 30),
        [...plans, plan('d', 'Gold copy', volume: 50)],
        today: today,
      );
      expect(ambiguous.plan, isNull);
      expect(ambiguous.candidateCount, 2);
    });

    test('unlimited matches unlimited; name volume counts; archived out', () {
      final plans = [
        plan('a', '1 month, unlimited'),
        plan('b', '۱ ماه، ۵۰ گیگ'),
        plan('c', 'Gold', volume: 50, archived: true),
      ];
      expect(
        matchRecordSalePlan(
          forTemplate(volume: null, duration: 30),
          plans,
          today: today,
        ).plan!.id,
        'a',
      );
      expect(
        matchRecordSalePlan(
          forTemplate(volume: 50, duration: 30),
          plans,
          today: today,
        ).plan!.id,
        'b',
        reason: 'the archived stored-volume plan must not compete',
      );
    });

    test('duration can come from expiry; unknown duration never matches', () {
      final plans = [plan('a', 'Gold', volume: 50)];
      final expiry = DateTime(2027, 1, 15, 23).millisecondsSinceEpoch;
      expect(
        matchRecordSalePlan(
          forTemplate(volume: 50, expiry: expiry),
          plans,
          today: today,
        ).plan!.id,
        'a',
      );
      expect(
        matchRecordSalePlan(
          forTemplate(volume: 50),
          plans,
          today: today,
        ).candidateCount,
        0,
      );
    });
  });

  group('queue + consumed ids (repository)', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;
    late RecordSalesController controller;

    setUp(() async {
      AppLocalization.languageCode = 'en';
      tmp = await Directory.systemTemp.createTemp('poolland_record_sales');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
      controller = RecordSalesController(repo);
    });

    tearDown(() async {
      controller.dispose();
      AppLocalization.languageCode = 'fa';
      await store.close();
      await tmp.delete(recursive: true);
    });

    test(
      'ingest queues new, skips queued and recorded with a notice',
      () async {
        final link = linkOf([eventJson(), eventJson(eventId: 'evt-2')]);
        expect(controller.ingest(link), 2);
        expect(controller.pending, hasLength(2));

        expect(controller.ingest(link), 0, reason: 'already queued');
        var notices = controller.takeNotices();
        expect(notices.single.kind, RecordSalesNoticeKind.duplicatesSkipped);
        expect(notices.single.count, 2);

        await controller.markConsumed(controller.pending.first);
        expect(controller.pending.single.eventId, 'evt-2');
        expect(repo.isRecordSaleConsumed('evt-1'), isTrue);

        controller.clearPending();
        expect(controller.ingest(link), 1, reason: 'only evt-2 returns');
        expect(controller.pending.single.eventId, 'evt-2');
        notices = controller.takeNotices();
        expect(notices.single.count, 1);
      },
    );

    test('malformed links queue nothing and leave a notice', () {
      expect(controller.ingest('poolland://record-sales?v=1&events=!!!'), 0);
      expect(controller.hasPending, isFalse);
      expect(
        controller.takeNotices().single.kind,
        RecordSalesNoticeKind.invalidLink,
      );
      expect(controller.ingest(linkFor(const [])), 0);
      expect(
        controller.takeNotices().single.kind,
        RecordSalesNoticeKind.emptyLink,
      );
    });

    test('dismiss and cancel consume nothing; re-opening re-queues', () {
      final link = linkOf([eventJson(), eventJson(eventId: 'evt-2')]);
      controller.ingest(link);
      controller.dismiss(controller.pending.first);
      expect(repo.isRecordSaleConsumed('evt-1'), isFalse);
      controller.clearPending();
      expect(repo.isRecordSaleConsumed('evt-2'), isFalse);
      expect(controller.ingest(link), 2);
    });

    test('consumed ids persist across reload and are capped', () async {
      await repo.markRecordSaleConsumed('evt-1');
      final reloaded = AppRepository(store: store);
      expect(reloaded.isRecordSaleConsumed('evt-1'), isTrue);

      for (var i = 0; i < LocalStore.recordSalesConsumedCap + 5; i++) {
        await store.markRecordSalesConsumed('bulk-$i');
      }
      final ids = store.loadRecordSalesConsumedIds();
      expect(ids, hasLength(LocalStore.recordSalesConsumedCap));
      expect(ids.contains('evt-1'), isFalse, reason: 'oldest falls off');
      expect(ids.last, 'bulk-${LocalStore.recordSalesConsumedCap + 4}');
    });

    test(
      'consumed ids survive a backup restore, stay out of the file',
      () async {
        await repo.markRecordSaleConsumed('evt-1');
        final backup = store.exportAll();
        expect(jsonEncode(backup).contains('evt-1'), isFalse);
        await store.importAll(backup);
        expect(store.loadRecordSalesConsumedIds(), contains('evt-1'));
      },
    );

    test('undo requeue un-consumes and returns the event', () async {
      final link = linkOf([eventJson()]);
      controller.ingest(link);
      final event = controller.pending.single;
      await controller.markConsumed(event);
      expect(controller.hasPending, isFalse);
      await controller.requeueAfterUndo(event);
      expect(repo.isRecordSaleConsumed('evt-1'), isFalse);
      expect(controller.pending.single.eventId, 'evt-1');
    });

    test('return is scheduled only when the link queue empties, '
        'after the Undo window', () async {
      final delays = <Duration>[];
      final c = RecordSalesController(
        repo,
        returnScheduler: fakeScheduler(delays),
      );
      addTearDown(c.dispose);
      c.ingest(linkOf([eventJson(), eventJson(eventId: 'evt-2')]));
      c.dismiss(c.pending.first);
      expect(delays, isEmpty, reason: 'bulk queue not empty yet');
      await c.markConsumed(c.pending.single);
      expect(delays, hasLength(1));
      expect(
        delays.single,
        greaterThan(const Duration(seconds: 4)),
        reason: 'the Undo snackbar keeps its whole window',
      );
      expect(delays.single, lessThanOrEqualTo(RecordSalesController.undoWindow));
    });

    test('cancelling the queue returns at once; undo requeue '
        'cancels and re-arms', () async {
      final delays = <Duration>[];
      final scheduler = fakeScheduler(delays) as _FakeReturnScheduler;
      final c = RecordSalesController(repo, returnScheduler: scheduler);
      addTearDown(c.dispose);
      c.ingest(linkOf([eventJson()]));
      c.clearPending();
      expect(delays, [Duration.zero], reason: 'no snackbar to wait for');

      // Re-open, record, undo: the scheduled return is cancelled
      // and recording again schedules a fresh one.
      c.ingest(linkOf([eventJson()]));
      final event = c.pending.single;
      await c.markConsumed(event);
      expect(delays, hasLength(2));
      await c.requeueAfterUndo(event);
      expect(scheduler.cancels, greaterThan(0));
      expect(c.hasPending, isTrue);
      await c.markConsumed(event);
      expect(delays, hasLength(3));
    });

    test('a notice-only link returns after its reading time; '
        'no link, no return', () {
      final delays = <Duration>[];
      final c = RecordSalesController(
        repo,
        returnScheduler: fakeScheduler(delays),
      );
      addTearDown(c.dispose);
      c.noteNoticesShown(const [
        RecordSalesNotice(RecordSalesNoticeKind.invalidLink),
      ]);
      expect(delays, isEmpty, reason: 'manual use never returns');

      c.ingest('poolland://record-sales?v=1&events=!!!');
      c.noteNoticesShown(c.takeNotices());
      expect(delays.single, greaterThan(const Duration(seconds: 6)));
      expect(
        delays.single,
        lessThanOrEqualTo(const Duration(milliseconds: 6300)),
      );

      final delays2 = <Duration>[];
      final c2 = RecordSalesController(
        repo,
        returnScheduler: fakeScheduler(delays2),
      );
      addTearDown(c2.dispose);
      final link = linkOf([eventJson()]);
      c2.ingest(link);
      c2.noteNoticesShown(c2.takeNotices());
      expect(delays2, isEmpty, reason: 'live queue: no notice return');
    });
  });

  group('queue screen + sale form', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;
    late RecordSalesController controller;
    final navigatorKey = GlobalKey<NavigatorState>();
    final messengerKey = GlobalKey<ScaffoldMessengerState>();

    setUp(() async {
      AppLocalization.languageCode = 'en';
      tmp = await Directory.systemTemp.createTemp('poolland_record_sales_ui');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
      await repo.updateSettings(
        repo.settings.copyWith(
          setupDone: true,
          permissionsIntroDone: true,
          persianDigits: false,
          languageCode: 'en',
        ),
      );
      // Fake return scheduler: widget tests must not leave the
      // shared step-back timer pending at teardown (its timing is
      // covered by the plain controller tests).
      controller = RecordSalesController(
        repo,
        returnScheduler: _FakeReturnScheduler([], null),
      );
    });

    tearDown(() async {
      controller.dispose();
      AppLocalization.languageCode = 'fa';
      await store.close();
      await tmp.delete(recursive: true);
    });

    Widget harness({ValueNotifier<bool>? locked, bool withLock = false}) {
      // Stable across rebuilds: a fresh notifier per build would
      // resubscribe the coordinator every frame.
      final effectiveLocked = locked ?? ValueNotifier<bool>(false);
      return ChangeNotifierProvider<AppRepository>.value(
        value: repo,
        child: MaterialApp(
          navigatorKey: navigatorKey,
          scaffoldMessengerKey: messengerKey,
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light(),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.ltr,
            child: RecordSalesCoordinator(
              controller: controller,
              navigatorKey: navigatorKey,
              messengerKey: messengerKey,
              lockedListenable: effectiveLocked,
              readinessListenable: repo,
              isReady: () => !effectiveLocked.value,
              child: withLock
                  ? AppLockGate(
                      lockedNotifier: effectiveLocked,
                      child: child ?? const SizedBox(),
                    )
                  : (child ?? const SizedBox()),
            ),
          ),
          home: const Scaffold(body: Center(child: Text('home'))),
        ),
      );
    }

    /// Tap a button whose handler writes to Hive, in the real zone.
    ///
    /// A Hive write started from the FakeAsync zone strands its
    /// real-I/O continuations there and hangs store.close() in
    /// tearDown (the repo's known Release #98 trap, which is why no
    /// other widget test taps a saving button). Dispatching the tap
    /// inside runAsync starts the whole save chain in the real zone,
    /// where the writes simply complete; pumps afterwards rebuild.
    Future<void> tapReal(
      WidgetTester tester,
      Finder finder,
      bool Function() condition,
    ) async {
      await tester.runAsync(() async {
        await tester.tap(finder);
        for (var i = 0; i < 100 && !condition(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(condition(), isTrue, reason: 'condition never became true');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> pumpTall(WidgetTester tester, Widget app) async {
      tester.view.physicalSize = const Size(600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(app);
      await tester.pump();
    }

    testWidgets('matched event records through the sale form as credit, '
        'is consumed, and never records twice', (tester) async {
      await tester.runAsync(() => repo.addCustomer(name: 'ali_vpn'));
      final expiry = J.addDays(J.today, 29);
      final link = linkOf([
        eventJson(
          expiryEpochMs: DateTime(
            expiry.year,
            expiry.month,
            expiry.day,
            23,
            59,
          ).millisecondsSinceEpoch,
        ),
      ]);
      await pumpTall(tester, harness());
      controller.ingest(link);
      await tester.pumpAndSettle();

      expect(find.byType(RecordSalesQueuePage), findsOneWidget);
      expect(find.text('Customer: ali_vpn'), findsOneWidget);
      // Seeded default plan: 1 month, 50 GB — exact volume+duration.
      expect(find.textContaining('Plan: 1 month, 50 GB'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      // Auto-record defaults to credit (نسیه): cash arrives via
      // bank SMS, so the form must not assume it was received.
      expect(find.text('Paid in full'), findsNothing);
      expect(find.textContaining('customer debt:'), findsOneWidget);
      await tapReal(
        tester,
        find.text('Record sale'),
        () => repo.subscriptions.isNotEmpty && !controller.hasPending,
      );

      final sub = repo.subscriptions.single;
      expect(sub.planName, '1 month, 50 GB');
      expect(sub.amount, 250000);
      expect(sub.startDate, J.today);
      expect(sub.endDate, expiry);
      expect(sub.dataLimitGb, 50);
      final income = repo.transactions
          .where((t) => t.kind == TxnKind.income)
          .toList();
      expect(income, hasLength(1));
      expect(income.single.credit, isTrue);
      expect(
        repo.transactions.where((t) => t.kind == TxnKind.receive),
        isEmpty,
        reason: 'credit sale receives nothing now',
      );
      expect(repo.isRecordSaleConsumed('evt-1'), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSalesQueuePage), findsNothing);
      expect(find.text('home'), findsOneWidget);

      // The same link again: skipped with a notice, no second sale.
      controller.ingest(link);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSalesQueuePage), findsNothing);
      expect(find.textContaining('already recorded'), findsOneWidget);
      expect(repo.subscriptions, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('cancelling the form and dismissing consume nothing', (
      tester,
    ) async {
      await tester.runAsync(() => repo.addCustomer(name: 'ali_vpn'));
      final link = linkOf([eventJson()]);
      await pumpTall(tester, harness());
      controller.ingest(link);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      // Back out of the sale form without saving.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(RecordSalesQueuePage), findsOneWidget);
      expect(controller.hasPending, isTrue);
      expect(repo.subscriptions, isEmpty);
      expect(repo.isRecordSaleConsumed('evt-1'), isFalse);

      await tester.tap(find.byKey(const ValueKey('record_sale_dismiss_evt-1')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.hasPending, isFalse);
      expect(repo.isRecordSaleConsumed('evt-1'), isFalse);
      expect(repo.subscriptions, isEmpty);
      // And the link can bring it back.
      expect(controller.ingest(link), 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('missing customer: create-new is an explicit choice, '
        'username prefilled as name and Telegram', (tester) async {
      final link = linkOf([eventJson(username: 'new_user')]);
      await pumpTall(tester, harness());
      controller.ingest(link);
      await tester.pumpAndSettle();
      expect(repo.customers, isEmpty);
      expect(find.text('Choose customer and record'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      // The chooser, not a forced contact form.
      expect(find.text('Choose customer'), findsOneWidget);
      expect(repo.customers, isEmpty);
      await tester.tap(
        find.byKey(const ValueKey('record_sale_create_customer')),
      );
      await tester.pumpAndSettle();
      // Contact form prefilled with the username; nothing created yet.
      expect(find.text('New contact'), findsOneWidget);
      expect(repo.customers, isEmpty);
      await tapReal(tester, find.text('Add'), () => repo.customers.isNotEmpty);
      await tester.pumpAndSettle();
      expect(repo.customers.single.name, 'new_user');
      expect(repo.customers.single.telegram, 'new_user');
      // Straight into the sale form for the new customer.
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('missing customer can pick an existing customer, '
        'searchable, with remembered mapping on consent', (tester) async {
      late Customer existing;
      await tester.runAsync(() async {
        existing = await repo.addCustomer(name: 'Ali Rezaei');
        await repo.addCustomer(name: 'Sara Karimi');
      });
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson(username: 'ali_vpn')]));
      await tester.pumpAndSettle();
      // Dispatch in the real zone: the chooser's remember-mapping
      // write continues this tap's async chain, and a Hive write
      // started in FakeAsync strands (the Release #98 trap).
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('record_sale_record_evt-1')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('Choose customer'), findsOneWidget);

      // Search narrows the list; no match leaves only create-new.
      await tester.enterText(find.byType(TextField).first, 'rezaei');
      // The chooser filters after the search debounce.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Ali Rezaei'), findsOneWidget);
      expect(find.text('Sara Karimi'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'zzz');
      // The chooser filters after the search debounce.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.text('Ali Rezaei'), findsNothing);
      expect(
        find.byKey(const ValueKey('record_sale_create_customer')),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).first, '');
      // The chooser filters after the search debounce.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();

      // Remember is opt-in: tick it, then pick the existing customer.
      await tester.tap(
        find.byKey(const ValueKey('record_sale_remember_mapping')),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      await tapReal(
        tester,
        find.byKey(ValueKey('record_sale_choose_${existing.id}')),
        () => repo.customerById(existing.id)?.telegram == 'ali_vpn',
      );
      await tester.pumpAndSettle();
      expect(repo.customers, hasLength(2), reason: 'no new customer forced');
      // The sale form opens for the chosen customer.
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(find.text('Ali Rezaei'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('without the remember tick, the Telegram field '
        'is untouched', (tester) async {
      late Customer existing;
      await tester.runAsync(() async {
        existing = await repo.addCustomer(name: 'Ali Rezaei');
      });
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson(username: 'ali_vpn')]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('record_sale_choose_${existing.id}')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(repo.customerById(existing.id)?.telegram, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('remembering over a different handle asks first; '
        'declining keeps it and still records', (tester) async {
      late Customer existing;
      await tester.runAsync(() async {
        existing = await repo.addCustomer(
          name: 'Ali Rezaei',
          telegram: '@old_handle',
        );
      });
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson(username: 'ali_vpn')]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('record_sale_remember_mapping')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('record_sale_choose_${existing.id}')),
      );
      await tester.pumpAndSettle();
      // Both values shown; nothing overwritten yet.
      expect(find.text('Replace the Telegram handle?'), findsOneWidget);
      expect(find.textContaining('@old_handle'), findsOneWidget);
      expect(repo.customerById(existing.id)?.telegram, '@old_handle');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(repo.customerById(existing.id)?.telegram, '@old_handle');
      expect(tester.takeException(), isNull);
    });

    testWidgets('ambiguous and archived matches are explicit '
        'choices in the chooser', (tester) async {
      late Customer second;
      await tester.runAsync(() async {
        await repo.addCustomer(name: 'ali');
        second = await repo.addCustomer(name: 'ali');
      });
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson(username: 'ali')]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      expect(find.text('Choose customer'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('record_sale_choose_${second.id}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('archived match is labelled and picking it restores',
        (tester) async {
      late Customer archived;
      await tester.runAsync(() async {
        archived = await repo.addCustomer(name: 'old_user');
        await repo.updateCustomer(archived.copyWith(archived: true));
      });
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson(username: 'old_user')]));
      await tester.pumpAndSettle();
      // Real-zone dispatch, as above: restoring writes to Hive in
      // this tap's async chain.
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('record_sale_record_evt-1')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('Archived'), findsWidgets);
      await tapReal(
        tester,
        find.byKey(ValueKey('record_sale_choose_${archived.id}')),
        () => repo.customerById(archived.id)?.archived == false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('record_sale_banner')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('queue and notices wait for the PIN unlock', (tester) async {
      await tester.runAsync(() async {
        await repo.addCustomer(name: 'ali_vpn');
        await repo.setPin('2468');
      });
      final locked = ValueNotifier<bool>(true);
      addTearDown(locked.dispose);
      await pumpTall(tester, harness(locked: locked, withLock: true));
      await tester.pumpAndSettle();
      expect(find.byType(LockScreen), findsOneWidget);

      controller.ingest(linkOf([eventJson()]));
      controller.ingest('poolland://record-sales?v=1&events=!!!');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(RecordSalesQueuePage), findsNothing);
      expect(find.textContaining('not valid'), findsNothing);
      expect(controller.hasPending, isTrue);

      for (final digit in '2468'.split('')) {
        await tester.tap(find.widgetWithText(TextButton, digit));
        await tester.pump();
      }
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.byType(LockScreen), findsNothing);
      expect(find.byType(RecordSalesQueuePage), findsOneWidget);
      expect(find.textContaining('not valid'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('undoing the saved sale re-queues the event', (tester) async {
      await tester.runAsync(() => repo.addCustomer(name: 'ali_vpn'));
      await pumpTall(tester, harness());
      controller.ingest(linkOf([eventJson()]));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('record_sale_record_evt-1')));
      await tester.pumpAndSettle();
      await tapReal(
        tester,
        find.text('Record sale'),
        () => repo.subscriptions.isNotEmpty && !controller.hasPending,
      );
      expect(find.text('Sale recorded'), findsWidgets);

      await tapReal(
        tester,
        find.text('Undo').first,
        () => repo.subscriptions.isEmpty && controller.hasPending,
      );
      expect(repo.isRecordSaleConsumed('evt-1'), isFalse);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSalesQueuePage), findsOneWidget);
      expect(tester.takeException(), isNull);
      // The sale snack was shown from the real zone (tapReal), so its
      // auto-hide timer is real too; dismiss it before the messenger
      // is disposed with the test.
      messengerKey.currentState?.clearSnackBars();
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 6)),
      );
      await tester.pumpAndSettle();
    });
  });
}

/// A return scheduler that records instead of stepping back.
class _FakeReturnScheduler extends ReturnToPreviousAppScheduler {
  _FakeReturnScheduler(this.delays, this.firedCallbacks)
    : super(mover: () async => true);

  final List<Duration> delays;
  final List<void Function()?>? firedCallbacks;
  int cancels = 0;

  @override
  void schedule(Duration delay, {void Function()? onFired}) {
    delays.add(delay);
    firedCallbacks?.add(onFired);
  }

  @override
  void cancel() {
    cancels++;
  }
}
