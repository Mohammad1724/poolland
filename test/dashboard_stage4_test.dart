import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/motion_kit.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

/// Dashboard redesign (timeline + month-end forecast): small cash-profit
/// row, forecast card extrapolated from the month so far, upcoming-events
/// timeline, and no recent-transactions list (that lives in its own tab).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_stage4');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.loadDemoData();
    // English harness: pin Latin digits too. The app default is now
    // Persian digits, and Money.sync would otherwise leak them into
    // these English expectations (amounts, counters).
    await repo.updateSettings(repo.settings.copyWith(persianDigits: false));
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Widget wrap(Widget child) {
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
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('business: small cash profit, forecast, timeline', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(DashboardPage(onNavigate: (_) {}, initialScope: TxnScope.business)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cash profit'), findsOneWidget);
    expect(find.text('This month'), findsOneWidget);
    expect(find.text('Profit this month (cash)'), findsNothing);
    expect(find.text('Received this month'), findsNothing);

    // Cash profit is deliberately small now (headline, not hero); the
    // forecast below it carries the display-size number.
    final profits = tester
        .widgetList<OdometerMoney>(find.byType(OdometerMoney))
        .where((w) => w.style?.fontSize == FontSizes.headline)
        .toList();
    expect(profits, hasLength(1), reason: 'exactly one small profit row');
    final now = DateTime.now();
    final expected = repo
        .summary(
          from: J.startOfMonth(now),
          to: J.endOfMonth(now),
          scope: TxnScope.business,
        )
        .profit;
    expect(profits.single.amount, expected);
    expect(
      tester
          .widgetList<OdometerMoney>(find.byType(OdometerMoney))
          .where((w) => w.style?.fontSize == FontSizes.hero),
      isEmpty,
    );

    // Forecast card, honestly labelled with its basis.
    expect(find.text('Month-end forecast'), findsOneWidget);
    expect(find.text('If this pace continues'), findsOneWidget);
    expect(find.text('Projected income'), findsOneWidget);
    expect(find.text('Projected expenses'), findsOneWidget);

    // Timeline instead of recent transactions / metric cards.
    await tester.scrollUntilVisible(
      find.text('Upcoming'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Upcoming'), findsOneWidget);
    expect(find.text('Recent transactions'), findsNothing);
    expect(find.byType(TxnTile), findsNothing);
    expect(find.text('Business payables'), findsNothing);
    expect(find.text('Business cash balance (today)'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('period change keeps the hero label correct', (tester) async {
    await tester.pumpWidget(
      wrap(DashboardPage(onNavigate: (_) {}, initialScope: TxnScope.business)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();

    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Cash profit'), findsOneWidget);
    expect(find.text('Profit this month (cash)'), findsNothing);
    expect(find.text('This month'), findsNothing);
  });

  testWidgets('personal: no duplicate Personal chip, scope switch intact', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pumpAndSettle();

    // Only the scope-switcher tab says Personal now.
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(find.text('Cash profit'), findsOneWidget);
    expect(find.text('Month-end forecast'), findsOneWidget);
    expect(find.text('Business receivables'), findsNothing);
    // Income/expense detail rows are whole labels, never ellipsised
    // fragments squeezed beside the profit figure.
    for (final label in ['Income received', 'Expenses paid']) {
      final text = tester.widget<Text>(find.text(label));
      expect(text.overflow, isNot(TextOverflow.ellipsis), reason: label);
    }
    // Month progress fills from the start edge.
    final fill = tester.widget<FractionallySizedBox>(
      find.byKey(const ValueKey('forecast_progress_fill')),
    );
    expect(fill.widthFactor, inInclusiveRange(0, 1));
    final align = tester.widget<Align>(
      find.ancestor(
        of: find.byKey(const ValueKey('forecast_progress_fill')),
        matching: find.byType(Align),
      ),
    );
    expect(align.alignment, AlignmentDirectional.centerStart);
  });

  testWidgets('no greeting, no recent transactions, timeline present', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pumpAndSettle();

    // Month header only — the greeting is gone.
    expect(find.text('Hello'), findsNothing);
    expect(find.text(J.mLabel(DateTime.now())), findsOneWidget);
    // Recent transactions moved to their own tab.
    expect(find.text('Recent transactions'), findsNothing);
    expect(find.byType(TxnTile), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Upcoming'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Upcoming'), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('forecast extrapolates month-to-date cash flow at daily pace', () {
    // 15 Azar: 15 of 30 days elapsed, so the projection doubles the
    // cash flow recorded so far. Refunds count as cash out.
    final forecast = Ledger.forecastMonth(
      const Summary(incomeCash: 100, received: 50, expenseCash: 40, refunds: 10),
      now: J.toDate(1405, 9, 15),
    );
    expect(forecast.elapsedDays, 15);
    expect(forecast.totalDays, 30);
    expect(forecast.remainingDays, 15);
    expect(forecast.incomeSoFar, 150);
    expect(forecast.expenseSoFar, 50);
    expect(forecast.projectedIncome, 300);
    expect(forecast.projectedExpense, 100);
    expect(forecast.projectedProfit, 200);

    // Last day of the month: forecast equals what actually happened.
    final done = Ledger.forecastMonth(
      const Summary(incomeCash: 100, expenseCash: 40),
      now: J.toDate(1405, 9, 30),
    );
    expect(done.projectedProfit, 60);
    expect(done.progress, 1);
  });

  testWidgets('personal timeline: budget near limit becomes an event', (
    tester,
  ) async {
    final now = DateTime.now();
    // Seeding writes to Hive (real file IO). Awaiting that directly in
    // the testWidgets body deadlocks under FakeAsync — runAsync only.
    await tester.runAsync(() async {
      final cat = await repo.addCategory(
        'TimelineBudgetCat',
        TxnKind.expense,
        scope: TxnScope.personal,
      );
      await repo.addBudget(
        Budget(id: 'timeline-budget', categoryId: cat.id, limit: 100000),
      );
      await repo.addTxn(
        Txn(
          id: 'timeline-budget-txn',
          kind: TxnKind.expense,
          amount: 90000,
          date: now,
          categoryId: cat.id,
          scope: TxnScope.personal,
          createdAt: now,
        ),
      );
    });
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.text('TimelineBudgetCat'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('TimelineBudgetCat'), findsOneWidget);
    expect(find.textContaining('Budget near its limit'), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('txn row: no duplicate title, no No customer, one info line',
      (tester) async {
    final now = DateTime(2026, 12, 15, 11, 19);
    await tester.pumpWidget(
      wrap(
        TxnTile(
          txn: Txn(
            id: 'x1',
            kind: TxnKind.expense,
            amount: 180000,
            date: now,
            scope: TxnScope.personal,
            note: 'Blue Bank',
            createdAt: now,
          ),
          categoryName: 'Supermarket › Supermarket',
          customerName: 'No customer',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Supermarket'), findsOneWidget);
    expect(find.textContaining('No customer'), findsNothing);
    // Note, date and Cash share the single subtitle line.
    final sub = find.textContaining('Blue Bank');
    expect(sub, findsOneWidget);
    expect(tester.widget<Text>(sub).data, contains('Cash'));
    expect(tester.widget<Text>(sub).maxLines, 1);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('personal: no breakdown or 6-month card on dashboard', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.text('Upcoming'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Monthly budgets'), findsNothing);
    expect(find.text('Last 6 months'), findsNothing);
    expect(find.text('Recorded expenses'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
