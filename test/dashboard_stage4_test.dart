import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/motion_kit.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

/// Stage 4 dashboard declutter: one hero number (cash profit for the
/// selected period), a compact income/expense row, no third repetition of
/// the income figure, no duplicate chips, receivables/payables kept clear,
/// and the personal/business scope switch preserved.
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

  testWidgets('business: hero is cash profit at FontSizes.hero', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(DashboardPage(onNavigate: (_) {}, initialScope: TxnScope.business)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cash profit'), findsOneWidget);
    expect(find.text('This month'), findsOneWidget);
    // The old period-hardcoded labels are gone.
    expect(find.text('Profit this month (cash)'), findsNothing);
    expect(find.text('Received this month'), findsNothing);

    final heroes = tester
        .widgetList<OdometerMoney>(find.byType(OdometerMoney))
        .where((w) => w.style?.fontSize == FontSizes.hero)
        .toList();
    expect(heroes, hasLength(1), reason: 'exactly one hero number');
    final now = DateTime.now();
    final expected = repo
        .summary(
          from: J.startOfMonth(now),
          to: J.endOfMonth(now),
          scope: TxnScope.business,
        )
        .profit;
    expect(heroes.single.amount, expected);

    // Compact income/expense row under the hero, once each.
    expect(find.text('Income received'), findsOneWidget);
    expect(find.text('Expenses paid'), findsOneWidget);

    // Receivables/payables and cash balance stay clear.
    expect(find.text('Business receivables'), findsOneWidget);
    expect(find.text('Business payables'), findsOneWidget);
    expect(find.text('Business cash balance (today)'), findsOneWidget);
  });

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
    expect(find.text('Business receivables'), findsNothing);
  });

  testWidgets('no greeting, no idle SMS card, recent capped at 5', (
    tester,
  ) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pumpAndSettle();

    // Month header only — the greeting is gone.
    expect(find.text('Hello'), findsNothing);
    expect(find.text(J.mLabel(DateTime.now())), findsOneWidget);
    // SMS card appears only with a pending review queue.
    if (repo.smsPendingCount == 0) {
      expect(find.text('Bank SMS'), findsNothing);
    }
    // Recent transactions: at most 5 rows plus the «All» action.
    await tester.scrollUntilVisible(
      find.text('Recent transactions'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TxnTile).evaluate().length, lessThanOrEqualTo(5));
    expect(find.text('All'), findsWidgets);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('breakdown collapsed to top 3, More expands', (tester) async {
    // Five personal expense categories with huge amounts so they top
    // the breakdown regardless of demo data.
    final now = DateTime.now();
    // Seeding writes to Hive (real file IO). Awaiting that directly in
    // the testWidgets body deadlocks under FakeAsync — the future never
    // completes and the suite hangs with no log. runAsync is the only
    // safe way (same rule as app_smoke/subcategory tests).
    await tester.runAsync(() async {
      for (var i = 1; i <= 5; i++) {
        final cat = await repo.addCategory(
          'ZetaCat$i',
          TxnKind.expense,
          scope: TxnScope.personal,
        );
        await repo.addTxn(
          Txn(
            id: 'zeta-$i',
            kind: TxnKind.expense,
            amount: (6 - i) * 100000000.0,
            date: now,
            categoryId: cat.id,
            scope: TxnScope.personal,
            createdAt: now,
          ),
        );
      }
    });
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    // Bounded pumps, never pumpAndSettle: a stray repeating animation
    // must fail this test fast, not hang the whole CI run.
    await tester.pump(const Duration(milliseconds: 500));

    await tester.scrollUntilVisible(
      find.text('Recorded expenses'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    Finder breakdownCat(String n) => find.descendant(
      of: find.byKey(const ValueKey('expense_breakdown')),
      matching: find.text(n),
    );
    expect(breakdownCat('ZetaCat1'), findsOneWidget);
    expect(breakdownCat('ZetaCat3'), findsOneWidget);
    expect(breakdownCat('ZetaCat4'), findsNothing);
    expect(breakdownCat('ZetaCat5'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('More').first,
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('More').first);
    await tester.pump(const Duration(milliseconds: 500));
    expect(breakdownCat('ZetaCat4'), findsOneWidget);
    expect(breakdownCat('ZetaCat5'), findsOneWidget);
    expect(find.text('Show less'), findsWidgets);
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

  testWidgets('personal: budget and 6 months share one card', (tester) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.text('Monthly budgets'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Monthly budgets'), findsOneWidget);
    expect(find.text('Last 6 months'), findsOneWidget);
    // Both headers live under the same Card ancestor.
    final budgetCard = find.ancestor(
      of: find.text('Monthly budgets'),
      matching: find.byType(Card),
    );
    final trendCard = find.ancestor(
      of: find.text('Last 6 months'),
      matching: find.byType(Card),
    );
    expect(budgetCard, findsWidgets);
    expect(
      tester.element(budgetCard.first),
      same(tester.element(trendCard.first)),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
