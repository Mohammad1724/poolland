import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/telegram_reminder.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/customer_detail_page.dart';
import 'package:poolland/ui/customers_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_urgency');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.reload();
    AppLocalization.languageCode = 'en';
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Widget wrap(Widget child) => ChangeNotifierProvider<AppRepository>.value(
    value: repo,
    child: MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('fa')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.dark(),
      home: Scaffold(body: child),
    ),
  );

  Future<Customer> addSub(
    String name,
    double opening,
    int endInDays, {
    DateTime? promise,
  }) async {
    final c = await repo.addCustomer(name: name, openingBalance: opening);
    await store.putSubscription(
      Subscription(
        id: 'sub-$name',
        customerId: c.id,
        planName: 'Plan',
        startDate: J.addDays(J.today, endInDays - 30),
        endDate: J.addDays(J.today, endInDays),
        amount: 100000,
        createdAt: J.today,
      ),
    );
    if (promise != null) {
      await repo.setPaymentPromise(c, promise);
    }
    await repo.reload();
    return repo.customerById(c.id)!;
  }

  test('urgency rank order', () {
    int rank(double b, int? d) =>
        Ledger.urgencyRank(balance: b, daysLeft: d, reminderDays: 3);
    expect(rank(100, -2), 0); // debtor + expired
    expect(rank(100, 20), 1); // debtor
    expect(rank(100, null), 1);
    expect(rank(0, 2), 2); // near expiry
    expect(rank(0, -1), 2); // expired, settled
    expect(rank(-100, 20), 3); // creditor
    expect(rank(0, 20), 4); // settled
    expect(rank(0, null), 4);
  });

  test('relative expiry text, both languages', () {
    AppLocalization.languageCode = 'fa';
    expect(Fmt.relativeExpiry(45), '۴۵ روز مانده');
    expect(Fmt.relativeExpiry(-23), '۲۳ روز از انقضا گذشته');
    expect(Fmt.relativeExpiry(0), 'امروز منقضی می‌شود');
    AppLocalization.languageCode = 'en';
    expect(Fmt.relativeExpiry(45, persian: false), '45 days left');
    expect(Fmt.relativeExpiry(-23, persian: false), '23 days since expiry');
  });

  test('debt age is honest: crossing date or unknown', () {
    final c = Customer(
      id: 'c1',
      name: 'A',
      openingBalance: 500,
      createdAt: DateTime(2026, 1, 1),
    );
    Txn t(String id, TxnKind kind, double amount, int day, {bool credit = false}) =>
        Txn(
          id: id,
          kind: kind,
          amount: amount,
          date: DateTime(2026, 1, day),
          customerId: 'c1',
          credit: credit,
          createdAt: DateTime(2026, 1, day),
        );
    // Opening debt never cleared: age unknown, never fabricated.
    expect(Ledger.debtSince(c, const []), isNull);
    final txns = [
      t('1', TxnKind.receive, 500, 5),
      t('2', TxnKind.income, 300, 10, credit: true),
      t('3', TxnKind.receive, 100, 12),
    ];
    expect(Ledger.debtSince(c, txns), DateTime(2026, 1, 10));
    expect(Ledger.lastPaymentDate(c, txns), DateTime(2026, 1, 12));
    // Fully settled again: no debt age.
    expect(
      Ledger.debtSince(c, [...txns, t('4', TxnKind.receive, 200, 15)]),
      isNull,
    );
  });

  test('payment promise persists and clears, old records decode', () async {
    final legacy = Customer.fromMap({
      'id': 'old',
      'name': 'Old',
      'createdAt': 0,
    });
    expect(legacy.paymentPromiseDate, isNull);

    final c = await repo.addCustomer(name: 'Promiser', openingBalance: 1000);
    final day = J.addDays(J.today, 4);
    await repo.setPaymentPromise(c, day);
    final stored = store.loadCustomers().firstWhere((e) => e.id == c.id);
    expect(J.sameDay(stored.paymentPromiseDate!, day), isTrue);

    await repo.setPaymentPromise(repo.customerById(c.id)!, null);
    final cleared = store.loadCustomers().firstWhere((e) => e.id == c.id);
    expect(cleared.paymentPromiseDate, isNull);
  });

  test('telegram reminder text and share link', () {
    AppLocalization.languageCode = 'fa';
    final text = debtReminderText('ابوطالب', 380000);
    expect(text, contains('ابوطالب'));
    expect(text, contains('۳۸۰٬۰۰۰'));
    final uri = telegramShareUri(text);
    expect(uri.host, 't.me');
    expect(uri.queryParameters['text'], text);
  });

  testWidgets('list defaults to urgency, summary card toggles filter, '
      'today line appears', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Hive writes must never be awaited in testWidgets (FakeAsync
    // deadlock); seed through runAsync like app_lock_widget_test.
    await tester.runAsync(() async {
      await addSub('Settled Sara', 0, 40);
      await addSub('Debtor Dana', 200000, 40);
      await addSub('Expired Ebi', 100000, -5, promise: J.today);
      await addSub('Near Neda', 0, 2);
    });

    await tester.pumpWidget(wrap(const CustomersPage()));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));

    double dy(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(dy('Expired Ebi'), lessThan(dy('Debtor Dana')));
    expect(dy('Debtor Dana'), lessThan(dy('Near Neda')));
    expect(dy('Near Neda'), lessThan(dy('Settled Sara')));
    expect(
      find.byKey(const ValueKey('customers_today_line')),
      findsOneWidget,
    );

    // Summary card filters, tapping again clears.
    await tester.tap(
      find.byKey(const ValueKey('customer_summary_Debtors')),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Settled Sara'), findsNothing);
    expect(find.text('Debtor Dana'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('customer_summary_Debtors')),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Settled Sara'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('promise sheet is opaque over the page', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await tester.runAsync(
      () => repo.addCustomer(name: 'Promise Poya', openingBalance: 50000),
    );
    await tester.pumpWidget(wrap(CustomerDetailPage(customer: c!)));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('customer_promise_pill')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    final sheet = tester.widget<Container>(
      find.byKey(const ValueKey('customer_promise_sheet')),
    );
    final decoration = sheet.decoration! as BoxDecoration;
    expect(decoration.color, isNot(Colors.transparent));
    expect(decoration.color!.a, 1);
    expect(find.text('Tomorrow'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('header menu order: contact first, delete last', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = await tester.runAsync(
      () => repo.addCustomer(
        name: 'Menu Mina',
        phone: '09120000000',
        telegram: 'mina',
        openingBalance: 50000,
      ),
    );
    await tester.pumpWidget(wrap(CustomerDetailPage(customer: c!)));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('customer_header_menu')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));

    double dy(String label) => tester.getTopLeft(find.text(label)).dy;
    expect(dy('Call'), lessThan(dy('Message on Telegram')));
    expect(dy('Message on Telegram'), lessThan(dy('Edit')));
    expect(dy('Edit'), lessThan(tester.getTopLeft(find.text('Balance adjustment').last).dy));
    expect(dy('Manual transaction'), lessThan(dy('Copy summary')));
    expect(dy('Copy summary'), lessThan(dy('PDF statement')));
    expect(dy('PDF statement'), lessThan(dy('Delete customer')));
    expect(tester.takeException(), isNull);
  });
}
