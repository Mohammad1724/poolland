import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/data/dashboard_layout.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DashboardLayout model', () {
    test('specified defaults per scope, in order', () {
      expect(DashboardLayout.defaults(TxnScope.personal).shown, [
        DashboardSection.trend,
        DashboardSection.pending,
        DashboardSection.recent,
      ]);
      expect(DashboardLayout.defaults(TxnScope.business).shown, [
        DashboardSection.trend,
        DashboardSection.customers,
      ]);
      // Scope-bound sections never leak across.
      expect(
        DashboardLayout.defaults(TxnScope.personal).order,
        isNot(contains(DashboardSection.customers)),
      );
      expect(
        DashboardLayout.defaults(TxnScope.business).order,
        isNot(contains(DashboardSection.pending)),
      );
    });

    test('encode writes v4 and round-trips order and visibility', () {
      final layout = DashboardLayout.defaults(TxnScope.business)
          .toggled(DashboardSection.profit, true)
          .shifted(DashboardSection.customers, -1)
          .toggled(DashboardSection.trend, false);
      expect(layout.encode(), startsWith('v4:'));
      final parsed = DashboardLayout.parse(
        layout.encode(),
        TxnScope.business,
      );
      expect(parsed.order, layout.order);
      expect(parsed.visible, layout.visible);
    });

    test('pre-spec layouts reset once to the specified defaults', () {
      for (final encoded in [
        'profit,upcoming|forecast', // legacy visible|hidden
        'v2:profit,forecast,upcoming,trend,recent|profit,forecast,upcoming',
        'v2:cash,profit|profit',
        // v3 arrangement from 1.7.7 still showed breakdown on his phone.
        'v3:trend,pending,recent,breakdown|trend,pending,recent,breakdown',
      ]) {
        expect(
          DashboardLayout.parse(encoded, TxnScope.personal).shown,
          DashboardLayout.defaults(TxnScope.personal).shown,
          reason: encoded,
        );
        expect(
          DashboardLayout.parse(encoded, TxnScope.business).shown,
          DashboardLayout.defaults(TxnScope.business).shown,
          reason: encoded,
        );
      }
    });

    test('v4 unknown ids dropped, missing sections appended hidden', () {
      final parsed = DashboardLayout.parse(
        'v4:trend,from_the_future,pending|trend,pending',
        TxnScope.personal,
      );
      expect(parsed.shown, [
        DashboardSection.trend,
        DashboardSection.pending,
      ]);
      expect(parsed.order, contains(DashboardSection.budgets));
      expect(parsed.visible, isNot(contains(DashboardSection.budgets)));
      expect(parsed.order, isNot(contains(DashboardSection.customers)));
    });

    test('moved uses ReorderableListView index semantics', () {
      final layout = DashboardLayout.defaults(TxnScope.personal);
      final moved = layout.moved(0, 3);
      expect(moved.order[2], DashboardSection.trend);
      expect(layout.moved(0, 0).order, layout.order);
    });

    test('settings map round-trips both layouts', () {
      const settings = AppSettings(
        dashboardLayoutPersonal: 'v4:trend,pending,recent|trend,pending',
        dashboardLayoutBusiness: 'v4:trend,customers|trend,customers',
      );
      final restored = AppSettings.fromMap(settings.toMap());
      expect(
        restored.dashboardLayoutPersonal,
        'v4:trend,pending,recent|trend,pending',
      );
      expect(
        restored.dashboardLayoutBusiness,
        'v4:trend,customers|trend,customers',
      );
    });
  });

  group('dashboard layout persistence', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_layout');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.loadDemoData();
      await repo.updateSettings(repo.settings.copyWith(persianDigits: false));
    });

    tearDown(() async {
      await store.close();
      await tmp.delete(recursive: true);
    });

    // Persistence logic, tested in real async where Hive writes simply
    // complete. There is deliberately no widget test for the arrange
    // sheet: a tap there starts a Hive write from the FakeAsync zone,
    // whose real-I/O continuations strand in the fake zone and leave a
    // pending timer / hang store.close() in tearDown (Release #98).
    test('toggle + move up persist, reset restores default', () async {
      final layout = DashboardLayout.defaults(TxnScope.personal)
          .toggled(DashboardSection.pending, false)
          .shifted(DashboardSection.recent, -1);
      await repo.updateSettings(
        repo.settings.copyWith(dashboardLayoutPersonal: layout.encode()),
      );

      final stored = store.loadSettings();
      final saved = DashboardLayout.parse(
        stored.dashboardLayoutPersonal,
        TxnScope.personal,
      );
      expect(saved.visible, contains(DashboardSection.recent));
      expect(saved.visible, isNot(contains(DashboardSection.pending)));
      expect(
        saved.order.indexOf(DashboardSection.recent),
        DashboardLayout.defaults(
          TxnScope.personal,
        ).order.indexOf(DashboardSection.recent) - 1,
      );
      // Business layout untouched: scopes are stored separately.
      expect(stored.dashboardLayoutBusiness, isEmpty);

      await repo.updateSettings(
        repo.settings.copyWith(
          dashboardLayoutPersonal: DashboardLayout.defaults(
            TxnScope.personal,
          ).encode(),
        ),
      );
      final reset = DashboardLayout.parse(
        store.loadSettings().dashboardLayoutPersonal,
        TxnScope.personal,
      );
      expect(reset.shown, DashboardLayout.defaults(TxnScope.personal).shown);
    });
  });
}
