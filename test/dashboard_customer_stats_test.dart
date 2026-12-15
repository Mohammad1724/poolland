import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Business-dashboard customer counts and subscription volume data.
/// Plain tests only: no widget test here triggers a Hive write from
/// FakeAsync (see dashboard_layout_test for why that hangs).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 15, 12);

  Customer customer(String id, {bool archived = false}) => Customer(
    id: id,
    name: id,
    createdAt: DateTime(2026, 1, 1),
    archived: archived,
  );

  Subscription sub(
    String id,
    String customerId, {
    String planName = 'plan',
    int endsInDays = 30,
    double? dataLimitGb,
    double? usedGb,
  }) => Subscription(
    id: id,
    customerId: customerId,
    planName: planName,
    startDate: J.addDays(now, endsInDays - 30),
    endDate: J.addDays(now, endsInDays),
    createdAt: now,
    dataLimitGb: dataLimitGb,
    usedGb: usedGb,
  );

  group('Ledger.customerStats', () {
    test('distinct customers, archived excluded, expiring beats active', () {
      final stats = Ledger.customerStats(
        [
          customer('a'),
          customer('b'),
          customer('c'),
          customer('gone', archived: true),
          customer('idle'),
        ],
        [
          // a: one active + one expiring subscription -> expiring only.
          sub('a1', 'a', planName: 'p1', dataLimitGb: 50, usedGb: 10),
          sub('a2', 'a', planName: 'p2', endsInDays: 2, dataLimitGb: 50, usedGb: 10),
          // b: plain active.
          sub('b1', 'b', dataLimitGb: 50, usedGb: 10),
          // c: expired only -> neither active nor expiring.
          sub('c1', 'c', endsInDays: -1, dataLimitGb: 50, usedGb: 49),
          // Archived customer's live subscription counts for nothing.
          sub('g1', 'gone', dataLimitGb: 50, usedGb: 49),
        ],
        now: now,
        reminderDays: 3,
      );
      expect(stats.total, 4);
      expect(stats.active, 1);
      expect(stats.expiring, 1);
      expect(stats.nearVolumeLimit, 0);
      expect(stats.missingVolumeSubscriptions, 0);
    });

    test('superseded renewals are ignored', () {
      final stats = Ledger.customerStats(
        [customer('a')],
        [
          // Older period of the same plan, nearly out of volume and
          // about to expire — superseded by the renewal below.
          sub('old', 'a', endsInDays: 1, dataLimitGb: 50, usedGb: 49),
          sub('new', 'a', endsInDays: 31, dataLimitGb: 50, usedGb: 1),
        ],
        now: now,
        reminderDays: 3,
      );
      expect(stats.active, 1);
      expect(stats.expiring, 0);
      expect(stats.nearVolumeLimit, 0);
    });

    test('near volume limit is volume-based, 80% and above', () {
      final stats = Ledger.customerStats(
        [customer('a'), customer('b'), customer('c'), customer('d')],
        [
          sub('a1', 'a', dataLimitGb: 50, usedGb: 39.9), // 79.8% -> no
          sub('b1', 'b', dataLimitGb: 50, usedGb: 40), // exactly 80% -> yes
          sub('c1', 'c', dataLimitGb: 50, usedGb: 55), // over -> yes
          // Expiring tomorrow but volume barely used: expiring, and
          // NOT near the volume limit.
          sub('d1', 'd', endsInDays: 1, dataLimitGb: 50, usedGb: 1),
        ],
        now: now,
        reminderDays: 3,
      );
      expect(stats.nearVolumeLimit, 2);
      expect(stats.expiring, 1);
      expect(stats.active, 3);
    });

    test('missing volume is counted honestly, never guessed', () {
      final stats = Ledger.customerStats(
        [customer('a'), customer('b'), customer('c')],
        [
          sub('a1', 'a'), // neither recorded
          sub('b1', 'b', dataLimitGb: 50), // used unknown
          sub('c1', 'c', usedGb: 49), // total unknown
          // Expired without volume: not current, not missing.
          sub('a0', 'a', planName: 'old', endsInDays: -5),
        ],
        now: now,
      );
      expect(stats.nearVolumeLimit, 0);
      expect(stats.missingVolumeSubscriptions, 3);
      expect(stats.missingVolumeCustomers, 3);
    });
  });

  group('volume model data', () {
    test('old maps without volume keys decode as unknown', () {
      final restoredSub = Subscription.fromMap({
        'id': 's1',
        'customerId': 'c1',
        'planName': '1 month, 50 GB',
        'startDate': now.millisecondsSinceEpoch,
        'endDate': J.addDays(now, 30).millisecondsSinceEpoch,
        'createdAt': now.millisecondsSinceEpoch,
      });
      expect(restoredSub.dataLimitGb, isNull);
      expect(restoredSub.usedGb, isNull);
      expect(restoredSub.volumeUpdatedAt, isNull);
      expect(restoredSub.volumeRatio, isNull);

      final restoredPlan = Plan.fromMap({'id': 'p1', 'name': 'old plan'});
      expect(restoredPlan.dataLimitGb, isNull);
    });

    test('volume round-trips and copyWith can clear it', () {
      final original = sub(
        's1',
        'c1',
        dataLimitGb: 50,
        usedGb: 42.5,
      ).copyWith(volumeUpdatedAt: now);
      final restored = Subscription.fromMap(original.toMap());
      expect(restored.dataLimitGb, 50);
      expect(restored.usedGb, 42.5);
      expect(restored.volumeUpdatedAt, now);
      expect(restored.volumeRatio, closeTo(0.85, 1e-9));

      final cleared = restored.copyWith(
        dataLimitGb: null,
        usedGb: null,
        volumeUpdatedAt: null,
      );
      expect(cleared.dataLimitGb, isNull);
      expect(cleared.usedGb, isNull);
      expect(cleared.volumeUpdatedAt, isNull);
      // Omitting the argument leaves the value alone.
      expect(restored.copyWith(note: 'x').usedGb, 42.5);

      const plan = Plan(id: 'p1', name: 'plan', dataLimitGb: 100);
      expect(Plan.fromMap(plan.toMap()).dataLimitGb, 100);
      expect(plan.copyWith(dataLimitGb: null).dataLimitGb, isNull);
      expect(plan.copyWith(note: 'x').dataLimitGb, 100);
    });

    test('plan name volume is only a prefill hint', () {
      expect(planVolumeGbFromName('1 month, 50 GB'), 50);
      expect(planVolumeGbFromName('۱ ماه، ۵۰ گیگ'), 50);
      expect(planVolumeGbFromName('3 months, 12.5 gigabytes'), 12.5);
      expect(planVolumeGbFromName('1 month, unlimited'), isNull);
      expect(planVolumeGbFromName('نامحدود یک‌ماهه'), isNull);
    });
  });

  group('volume inheritance through the repository', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_volume');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
    });

    tearDown(() async {
      await store.close();
      await tmp.delete(recursive: true);
    });

    test('sale inherits plan limit; renewal carries it, resets used',
        () async {
      final customer = await repo.addCustomer(name: 'Sara');
      final plan = await repo.addPlan(
        const Plan(
          id: '',
          name: '1 month, 50 GB',
          price: 250000,
          dataLimitGb: 50,
        ),
      );
      expect(plan.dataLimitGb, 50);

      final sold = await repo.sellSubscription(
        customer: customer,
        plan: plan,
        title: plan.name,
        price: plan.price,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: plan.price,
      );
      expect(sold.dataLimitGb, 50);
      expect(sold.usedGb, isNull);

      // Record usage, then renew: limit carries, used resets.
      await repo.saveSubscription(sold.copyWith(usedGb: 47));
      final renewed = await repo.renewSubscription(
        repo.subscriptionById(sold.id)!,
        received: plan.price,
      );
      expect(renewed.dataLimitGb, 50);
      expect(renewed.usedGb, isNull);
    });

    test('explicitly cleared limit does not re-inherit', () async {
      final customer = await repo.addCustomer(name: 'Reza');
      final plan = await repo.addPlan(
        const Plan(id: '', name: 'plan', price: 1000, dataLimitGb: 50),
      );
      final sold = await repo.sellSubscription(
        customer: customer,
        plan: plan,
        title: plan.name,
        price: plan.price,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        dataLimitGb: null,
        usedGb: null,
      );
      expect(sold.dataLimitGb, isNull);
      expect(sold.usedGb, isNull);
    });
  });
}
