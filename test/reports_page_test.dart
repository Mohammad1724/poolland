import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/reports_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_reports');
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
        theme: AppTheme.dark(),
        home: const Scaffold(body: ReportsPage()),
      ),
    );
  }

  testWidgets('compact header, hero profit, no duplicate specialist stats', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap());
    await tester.pump(const Duration(milliseconds: 300));

    // Previous-month chip is fully on screen, never clipped by a scroller.
    final prev = find.widgetWithText(AppChoiceChip, 'Previous month');
    expect(prev, findsOneWidget);
    expect(tester.getRect(prev).right, lessThanOrEqualTo(400));
    expect(
      find.byKey(const ValueKey('reports_hero_profit')),
      findsOneWidget,
    );

    // Extra ranges live behind More, still reachable.
    await tester.tap(find.widgetWithText(AppChoiceChip, 'More'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Last 3 months'), findsOneWidget);
    await tester.tapAt(const Offset(200, 100));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.scrollUntilVisible(
      find.text('At a glance'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Daily average income'), findsOneWidget);
    expect(find.text('Largest expense'), findsOneWidget);
    expect(find.text('Transactions count'), findsOneWidget);
    expect(find.text('Expense to income ratio'), findsNothing);
    expect(find.text('Peak spending day'), findsNothing);
    expect(find.text('Personal vs. Business share'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sources: compact bank rows, balances without duplicates', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap());
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Sources & balances'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Bank and payment sources'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Balances report'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump(const Duration(milliseconds: 100));
    // Income/expense rows duplicated آمار and are gone from balances.
    expect(find.text('Income received'), findsNothing);
    expect(find.text('Expenses paid'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('InfoRow never overflows narrow width with large text', (
    tester,
  ) async {
    AppLocalization.languageCode = 'en';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 260,
              child: MediaQuery(
                data: const MediaQueryData(
                  textScaler: TextScaler.linear(2),
                ),
                child: const InfoRow(
                  '1. A very long customer name from the bank rows',
                  Text('123,456,789 تومان'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(InfoRow), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
