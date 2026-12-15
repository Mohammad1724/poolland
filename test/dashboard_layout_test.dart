import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/dashboard_layout.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/theme.dart';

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

  group('dashboard arrange editor', () {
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

    Widget wrap() {
      AppLocalization.languageCode = 'en';
      return ChangeNotifierProvider<AppRepository>.value(
        value: repo,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light(),
          builder: (context, c) => Directionality(
            textDirection: TextDirection.ltr,
            child: c ?? const SizedBox(),
          ),
          home: Scaffold(body: DashboardPage(onNavigate: (_) {})),
        ),
      );
    }

    // Persistence logic, tested in real async where Hive writes simply
    // complete. The widget test below only proves the sheet opens and a
    // tap reaches this path.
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

    // A tap in the editor starts a Hive write from the FakeAsync zone.
    // That write is a chain of real file-I/O steps: each step completes
    // on the real event loop, but its continuation is queued as a
    // microtask in the fake zone and only runs on pump(). One
    // runAsync + a few pumps (the old settle) therefore leaves the
    // write stranded in Hive's queue, and store.close() in tearDown
    // then waits forever on a continuation nobody pumps — the 2-minute
    // timeout. Alternate runAsync/pump until the sheet rebuilds with
    // the saved value (setSheetState runs only after the write
    // completes), bounded so a real failure fails fast instead.
    Future<void> flushHiveWrite(
      WidgetTester tester,
      bool Function() done,
    ) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(done(), isTrue, reason: 'Hive write never completed');
    }

    testWidgets('arrange sheet opens and one toggle persists', (
      tester,
    ) async {
      // Tall surface: every editor row is on screen, no scrolling.
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(wrap());
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('dash_section_recent')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('dashboard_layout_edit')));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Arrange dashboard'), findsOneWidget);

      final switchFinder = find.byKey(
        const ValueKey('layout_switch_recent'),
      );
      expect(tester.widget<Switch>(switchFinder).value, isFalse);

      await tester.tap(switchFinder);
      await flushHiveWrite(
        tester,
        () => tester.widget<Switch>(switchFinder).value,
      );

      final saved = DashboardLayout.parse(
        repo.settings.dashboardLayoutPersonal,
        TxnScope.personal,
      );
      expect(saved.visible, contains(DashboardSection.recent));
      expect(repo.settings.dashboardLayoutBusiness, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
    }, timeout: const Timeout(Duration(minutes: 1)));
  });
}
