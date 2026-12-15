import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/data/dashboard_layout.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DashboardLayout model', () {
    test('quiet default: profit, forecast, upcoming shown', () {
      for (final scope in TxnScope.values) {
        final layout = DashboardLayout.defaults(scope);
        expect(layout.shown, [
          DashboardSection.profit,
          DashboardSection.forecast,
          DashboardSection.upcoming,
        ]);
      }
    });

    test('encode/parse round-trips order and visibility per scope', () {
      final layout = DashboardLayout.defaults(TxnScope.business)
          .toggled(DashboardSection.recent, true)
          .shifted(DashboardSection.recent, -5)
          .toggled(DashboardSection.forecast, false);
      final parsed = DashboardLayout.parse(
        layout.encode(),
        TxnScope.business,
      );
      expect(parsed.order, layout.order);
      expect(parsed.visible, layout.visible);
      expect(parsed.shown.first, DashboardSection.recent);
    });

    test('legacy visible|hidden encoding still parses', () {
      final parsed = DashboardLayout.parse(
        'profit,upcoming|forecast',
        TxnScope.personal,
      );
      expect(parsed.shown, [
        DashboardSection.profit,
        DashboardSection.upcoming,
      ]);
      expect(parsed.order[2], DashboardSection.forecast);
    });

    test('unknown ids dropped, missing sections appended hidden', () {
      final parsed = DashboardLayout.parse(
        'profit,from_the_future|forecast',
        TxnScope.personal,
      );
      expect(parsed.shown, [DashboardSection.profit]);
      expect(parsed.order, contains(DashboardSection.budgets));
      expect(parsed.visible, isNot(contains(DashboardSection.budgets)));
      // Business-only sections never leak into the personal layout.
      expect(parsed.order, isNot(contains(DashboardSection.cash)));
    });

    test('moved uses ReorderableListView index semantics', () {
      final layout = DashboardLayout.defaults(TxnScope.personal);
      final moved = layout.moved(0, 3);
      expect(moved.order[2], DashboardSection.profit);
      expect(layout.moved(0, 0).order, layout.order);
    });

    test('settings map round-trips both layouts', () {
      const settings = AppSettings(
        dashboardLayoutPersonal: 'profit|forecast',
        dashboardLayoutBusiness: 'cash,profit|forecast',
      );
      final restored = AppSettings.fromMap(settings.toMap());
      expect(restored.dashboardLayoutPersonal, 'profit|forecast');
      expect(restored.dashboardLayoutBusiness, 'cash,profit|forecast');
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
          .toggled(DashboardSection.recent, true)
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
