import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/data/dashboard_layout.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

/// The dashboard Mohammadreza specified on 2026-12-15: personal =
/// income/expense chart, bank SMS (collapsible), 10
/// recent transactions (collapsible); business = income/expense chart
/// and customer counts. Older sections (cash profit, forecast,
/// timeline) remain available through Customize.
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

  testWidgets('business: chart and customer counts only', (tester) async {
    await tester.pumpWidget(
      wrap(DashboardPage(onNavigate: (_) {}, initialScope: TxnScope.business)),
    );
    await tester.pump(const Duration(milliseconds: 500));

    // Chart first (both scope pages are mounted, so the title exists
    // twice), then the four customer counts.
    expect(find.text('Income and expense chart'), findsWidgets);
    expect(find.text('Expenses'), findsWidgets);
    expect(find.text('Incomes'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Total customers'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Total customers'), findsOneWidget);
    expect(find.text('Active customers'), findsOneWidget);
    expect(find.text('Customers expiring soon'), findsOneWidget);
    expect(find.text('Customers near volume limit'), findsOneWidget);
    expect(find.text('80% or more used'), findsOneWidget);
    // Count digits get a full line box (Persian ۱/۰ were clipped),
    // all four values the same height, each inside its grid cell
    // (the expiring count was clipped at the card edge).
    const labels = [
      'Total customers',
      'Active customers',
      'Customers expiring soon',
      'Customers near volume limit',
    ];
    final valueHeights = <double>[];
    for (final label in labels) {
      final valueRect = tester.getRect(
        find.byKey(ValueKey('customer_count_$label')),
      );
      final cellRect = tester.getRect(
        find.byKey(ValueKey('customer_metric_$label')),
      );
      expect(valueRect.height, greaterThanOrEqualTo(24 * 1.15), reason: label);
      expect(
        valueRect.left,
        greaterThanOrEqualTo(cellRect.left),
        reason: label,
      );
      expect(
        valueRect.right,
        lessThanOrEqualTo(cellRect.right),
        reason: label,
      );
      expect(
        valueRect.top,
        greaterThanOrEqualTo(cellRect.top),
        reason: label,
      );
      expect(
        valueRect.bottom,
        lessThanOrEqualTo(cellRect.bottom),
        reason: label,
      );
      valueHeights.add(valueRect.height);
    }
    expect(valueHeights, everyElement(closeTo(valueHeights.first, 0.5)));
    // Both cells in each grid row share one height, and the two
    // bottom values sit on the same baseline.
    double cellHeight(String label) =>
        tester.getSize(find.byKey(ValueKey('customer_metric_$label'))).height;
    expect(cellHeight(labels[0]), closeTo(cellHeight(labels[1]), 0.5));
    expect(cellHeight(labels[2]), closeTo(cellHeight(labels[3]), 0.5));
    expect(
      tester.getRect(find.byKey(ValueKey('customer_count_${labels[2]}'))).top,
      closeTo(
        tester.getRect(find.byKey(ValueKey('customer_count_${labels[3]}'))).top,
        0.5,
      ),
    );
    // Compact cells, not big empty boxes: label+value grouped, and
    // every count (zero included) at the same display size so the
    // Persian «۰» never reads as a tiny dot.
    expect(cellHeight(labels[0]), lessThan(72));
    expect(cellHeight(labels[2]), lessThan(92));
    for (final label in labels) {
      final value = tester.widget<Text>(
        find.byKey(ValueKey('customer_count_$label')),
      );
      // Display size, except a lone zero at hero size inside the
      // same line box (Vazirmatn «۰» is a tiny dot at 24).
      expect(
        value.style!.fontSize,
        value.data == '0' ? 32 : 24,
        reason: label,
      );
    }

    // The old default sections are hidden until arranged back in.
    expect(find.text('Cash profit'), findsNothing);
    expect(find.text('Month-end forecast'), findsNothing);
    expect(find.text('Upcoming'), findsNothing);
    expect(find.text('Business cash balance (today)'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('period change keeps the hero label correct', (tester) async {
    // Cash profit is an optional section now; arrange it back in.
    await tester.runAsync(() async {
      final layout = DashboardLayout.defaults(TxnScope.business)
          .toggled(DashboardSection.profit, true)
          .shifted(DashboardSection.profit, -2);
      await repo.updateSettings(
        repo.settings.copyWith(dashboardLayoutBusiness: layout.encode()),
      );
    });
    await tester.pumpWidget(
      wrap(DashboardPage(onNavigate: (_) {}, initialScope: TxnScope.business)),
    );
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('This month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();

    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Cash profit'), findsOneWidget);
    expect(find.text('Profit this month (cash)'), findsNothing);
    expect(find.text('This month'), findsNothing);
  });

  testWidgets('personal: chart, bank SMS, recent; scope switch intact',
      (tester) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));

    // Only the scope-switcher tab says Personal now.
    expect(find.text('Personal'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(find.text('Income and expense chart'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Bank SMS'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Bank SMS'), findsOneWidget);
    expect(find.text('10 recent transactions'), findsOneWidget);
    // Collapsed by default: no transaction rows until expanded.
    expect(find.byType(TxnTile), findsNothing);
    expect(find.text('Cash profit'), findsNothing);
    expect(find.text('Month-end forecast'), findsNothing);
    expect(find.text('Business receivables'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('bank SMS card shows five rows then open-all', (tester) async {
    // Tall surface: the expanded card (5 rows + open-all footer) is
    // taller than the default test viewport, and the lazy dashboard
    // list never builds the footer below the fold.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // 36 pending on his phone made the dashboard endless: cap the
    // card at five rows and send the rest to the full page.
    repo.smsSuggestions = [
      for (var i = 0; i < 7; i++)
        ParsedSms(
          message: SmsMessage(
            id: 'pending-$i',
            address: 'BANK',
            body: 'deposit $i',
            date: DateTime(2026, 12, 18, 10, i),
          ),
          bankName: 'Bank $i',
          amount: 100000.0 + i,
          direction: SmsDirection.deposit,
          confident: true,
        ),
    ];
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(
      find.text('Bank SMS'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Count chip still shows the whole queue (digit script follows
    // the global Persian-digits flag, so accept either).
    final chipText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('pending_count_chip')),
        matching: find.byType(Text),
      ),
    );
    expect(chipText.data, anyOf('7', '۷'));
    await tester.ensureVisible(find.text('Bank SMS'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Bank SMS'));
    await tester.pump(const Duration(milliseconds: 400));

    final list = find.byKey(const ValueKey('dashboard_bank_sms_list'));
    expect(list, findsOneWidget);
    expect(
      find.descendant(
        of: list,
        matching: find.byIcon(Icons.arrow_downward_rounded),
      ),
      findsNWidgets(5),
    );
    expect(find.text('Bank 5'), findsNothing);
    // English harness label; count digit may render Persian.
    expect(find.textContaining('Open all ('), findsOneWidget);

    // The footer exists and is wired; actually opening SmsPage is
    // covered elsewhere, and coordinate taps on this footer proved
    // flaky in CI (hit test / viewport), so assert the callback only.
    final openAll = find.byKey(const ValueKey('dashboard_bank_sms_open'));
    expect(openAll, findsOneWidget);
    expect(tester.widget<TextButton>(openAll).onPressed, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('no greeting; collapsible lists present and closed',
      (tester) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));

    // Month header only — the greeting is gone.
    expect(find.text('Hello'), findsNothing);
    expect(find.text(J.mLabel(DateTime.now())), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('10 recent transactions'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Bank SMS'), findsOneWidget);
    expect(find.text('10 recent transactions'), findsOneWidget);
    expect(find.byType(TxnTile), findsNothing);
    expect(find.text('Upcoming'), findsNothing);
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
      // The timeline is an optional section now; arrange it back in.
      final layout = DashboardLayout.defaults(TxnScope.personal)
          .toggled(DashboardSection.upcoming, true);
      await repo.updateSettings(
        repo.settings.copyWith(dashboardLayoutPersonal: layout.encode()),
      );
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

  testWidgets('txn row: no duplicate title, no No customer, full subtitle',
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
    // Date first, note after, shown in full: the subtitle wraps
    // instead of ellipsizing (the date/note were cut on the
    // customer page).
    final sub = find.textContaining('Blue Bank');
    expect(sub, findsOneWidget);
    final subData = tester.widget<Text>(sub).data!;
    expect(subData, contains('Cash'));
    expect(subData.indexOf('Blue Bank'), greaterThan(0));
    expect(tester.widget<Text>(sub).maxLines, isNull);
    expect(tester.widget<Text>(sub).overflow, isNot(TextOverflow.ellipsis));
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('txn row: contained category segment is not repeated',
      (tester) async {
    final now = DateTime(2026, 12, 15, 11, 19);
    await tester.pumpWidget(
      wrap(
        TxnTile(
          txn: Txn(
            id: 'x2',
            kind: TxnKind.income,
            amount: 400000,
            date: now,
            scope: TxnScope.business,
            createdAt: now,
          ),
          categoryName: 'Subscription renewal › Renewal',
          customerName: 'Ali',
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Subscription renewal'), findsOneWidget);
    expect(find.textContaining('› Renewal'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('personal: chart shown, breakdown and budgets hidden',
      (tester) async {
    await tester.pumpWidget(wrap(DashboardPage(onNavigate: (_) {})));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Income and expense chart'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('10 recent transactions'),
      200,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 20,
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Monthly budgets'), findsNothing);
    expect(find.text('Category breakdown'), findsNothing);
    expect(find.text('Recorded expenses'), findsNothing);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
