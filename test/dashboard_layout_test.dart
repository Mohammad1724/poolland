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

    // Bounded settle: taps in the editor save through Hive (real file
    // I/O), which never completes under FakeAsync, so pumpAndSettle
    // hangs on the pending write. Let the write finish in runAsync,
    // then pump a fixed number of frames for the sheet animation.
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
    }

    testWidgets(
      'toggle + move up persist, reset restores default',
      (tester) async {
        await tester.pumpWidget(wrap());
        await settle(tester);
        expect(
          find.byKey(const ValueKey('dash_section_recent')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const ValueKey('dashboard_layout_edit')),
        );
        await settle(tester);
        expect(find.text('Arrange dashboard'), findsOneWidget);

        // Show recent transactions and move it up once.
        await tester.tap(
          find.byKey(const ValueKey('layout_switch_recent')),
        );
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('layout_up_recent')));
        await settle(tester);

        final saved = DashboardLayout.parse(
          repo.settings.dashboardLayoutPersonal,
          TxnScope.personal,
        );
        expect(saved.visible, contains(DashboardSection.recent));
        final orderBefore = saved.order.indexOf(DashboardSection.recent);
        expect(
          orderBefore,
          lessThan(
            DashboardLayout.defaults(
              TxnScope.personal,
            ).order.indexOf(DashboardSection.recent),
          ),
        );
        // Business layout untouched: scopes are stored separately.
        expect(repo.settings.dashboardLayoutBusiness, isEmpty);

        // Close the sheet: the section is on the dashboard now.
        await tester.tapAt(const Offset(20, 20));
        await settle(tester);
        expect(
          find.byKey(const ValueKey('dash_section_recent')),
          findsOneWidget,
        );

        // Reset returns to the quiet default.
        await tester.tap(
          find.byKey(const ValueKey('dashboard_layout_edit')),
        );
        await settle(tester);
        await tester.tap(
          find.byKey(const ValueKey('dashboard_layout_reset')),
        );
        await settle(tester);
        final reset = DashboardLayout.parse(
          repo.settings.dashboardLayoutPersonal,
          TxnScope.personal,
        );
        expect(
          reset.shown,
          DashboardLayout.defaults(TxnScope.personal).shown,
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
