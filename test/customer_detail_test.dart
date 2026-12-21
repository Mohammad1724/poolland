import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/customer_detail_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';
import 'package:provider/provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_detail');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.loadDemoData();
    await repo.updateSettings(repo.settings.copyWith(persianDigits: false));
    // Multi-currency debtor for the breakdown test (real async here in
    // setUp; widget tests themselves never write Hive).
    final multi = await repo.addCustomer(
      name: 'Multi Currency',
      openingBalance: 100000,
    );
    await repo.addTxn(
      Txn(
        id: 'multi-usd-1',
        kind: TxnKind.income,
        amount: 10,
        currency: 'USD',
        rateToBase: 50000,
        date: DateTime(2026, 12, 1),
        customerId: multi.id,
        credit: true,
        createdAt: DateTime(2026, 12, 1),
      ),
    );
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Widget wrap(Widget child, {bool fa = false, double textScale = 1, bool light = false}) {
    AppLocalization.languageCode = fa ? 'fa' : 'en';
    return ChangeNotifierProvider<AppRepository>.value(
      value: repo,
      child: MaterialApp(
        locale: Locale(fa ? 'fa' : 'en'),
        supportedLocales: const [Locale('en'), Locale('fa')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: light ? AppTheme.light() : AppTheme.dark(),
        builder: (context, c) => Directionality(
          textDirection: fa ? TextDirection.rtl : TextDirection.ltr,
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: c ?? const SizedBox(),
          ),
        ),
        home: child,
      ),
    );
  }

  Customer richCustomer() => repo.customers.firstWhere(
    (c) =>
        repo.subsOfCustomer(c.id).length >= 2 &&
        repo.txnsOfCustomer(c.id).isNotEmpty,
    orElse: () => repo.customers.first,
  );

  testWidgets('calm layout: status, three actions, closed history', (
    tester,
  ) async {
    final customer = richCustomer();
    // Tall surface: the page is a lazy ListView and the summary card
    // sits below the fold at the default 800x600 test size.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(wrap(CustomerDetailPage(customer: customer)));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Account status'), findsOneWidget);
    // Subscription exists: no فروش beside تمدید; context actions only.
    expect(find.byKey(const ValueKey('customer_sell_action')), findsNothing);
    expect(find.byKey(const ValueKey('customer_renew_action')), findsOneWidget);
    expect(
      find.text('Current subscription').evaluate().isNotEmpty ||
          find.text('Latest subscription').evaluate().isNotEmpty,
      isTrue,
    );
    expect(find.text('Previous subscriptions'), findsOneWidget);
    expect(find.text('Transactions'), findsOneWidget);
    // Summary lives inside transactions now, hidden while closed.
    expect(find.text('12-month summary'), findsNothing);
    expect(find.text('Manual transaction'), findsNothing);
    // History starts closed: no transaction rows, no summary values.
    expect(find.byType(TxnTile), findsNothing);
    expect(find.text('Total purchases'), findsNothing);
    expect(tester.takeException(), isNull);

    // Opening transactions reveals the rows.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('customer_transactions')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('customer_transactions')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(TxnTile), findsWidgets);
    expect(find.text('12-month summary'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('header and subscription overflow keep every action', (
    tester,
  ) async {
    final customer = richCustomer();
    await tester.pumpWidget(wrap(CustomerDetailPage(customer: customer)));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.ensureVisible(
      find.byKey(const ValueKey('customer_header_menu')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('customer_header_menu')));
    await tester.pumpAndSettle();
    // Menu item plus the status-card affordance behind it.
    expect(find.text('Balance adjustment'), findsAtLeastNWidgets(2));
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Copy summary'), findsOneWidget);
    expect(find.text('PDF statement'), findsOneWidget);
    expect(find.text('Delete customer'), findsOneWidget);
    await tester.tapAt(const Offset(20, 400));
    await tester.pumpAndSettle();

    // Current subscription overflow: renew/edit/delete, no big circles.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('customer_current_sub_menu')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('customer_current_sub_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Edit subscription'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('overflow menus survive narrow width and large text', (
    tester,
  ) async {
    final customer = richCustomer();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: customer), textScale: 1.6),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('customer_header_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Delete customer'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(10, 700));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('customer_current_sub_menu')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('customer_current_sub_menu')));
    await tester.pumpAndSettle();
    expect(find.text('Edit subscription'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TagChip shrinks in bounded slots, natural in rows', (
    tester,
  ) async {
    const long = 'A very long subscription status label that cannot fit';
    await tester.pumpWidget(
      wrap(
        const Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 160,
                child: Row(
                  children: [
                    Expanded(child: Text('Plan')),
                    Flexible(
                      child: TagChip(long, color: Colors.teal, dense: true),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 160,
                child: Wrap(
                  children: [TagChip(long, color: Colors.teal, dense: true)],
                ),
              ),
              // Unbounded Row child: natural width, no Flexible error.
              Row(
                children: [
                  TagChip('Renewed', color: Colors.teal, dense: true),
                ],
              ),
            ],
          ),
        ),
        textScale: 1.6,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
    // Bounded chips stay inside their 160dp slots.
    for (final chip in find.byType(TagChip).evaluate().take(2)) {
      expect(
        (chip.renderObject! as RenderBox).size.width,
        lessThanOrEqualTo(160),
      );
    }
  });

  testWidgets('stored English note prefix renders in Persian, in full', (
    tester,
  ) async {
    final txn = Txn(
      id: 't1',
      kind: TxnKind.income,
      amount: 580000,
      date: DateTime(2026, 12, 1),
      credit: true,
      note: 'Sale: 2 ماهه 100 گیگ نامحدود تک کاربره',
      createdAt: DateTime(2026, 12, 1),
    );
    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: TxnTile(
            txn: txn,
            categoryName: 'Subscription sale',
            showCustomer: false,
          ),
        ),
        fa: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Sale:'), findsNothing);
    expect(find.textContaining('فروش:'), findsNothing); // prefix repeats title
    expect(find.byKey(const ValueKey('txn_credit_chip')), findsOneWidget);
    expect(find.textContaining('نامحدود تک کاربره'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty history and summary hidden, sale icon family', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fresh = Customer(
      id: 'fresh-1',
      name: 'مشتری تازه',
      createdAt: DateTime(2026, 12, 1),
    );
    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: fresh), fa: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // No «۰ مورد» cards opening to nothing; the 12-month summary lives
    // inside transactions now, so with no transactions both stay hidden.
    expect(find.byKey(const ValueKey('customer_previous_subs')), findsNothing);
    expect(find.byKey(const ValueKey('customer_transactions')), findsNothing);
    expect(find.text('خلاصهٔ ۱۲ ماهه'), findsNothing);
    expect(find.byIcon(Icons.local_offer_outlined), findsOneWidget);
    expect(find.byIcon(Icons.vpn_key_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hero amount start-aligned, plan name one shrinking line', (
    tester,
  ) async {
    final customer = richCustomer();
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: customer), fa: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // RTL start edge is the right: 360 - page 16 - card 16 padding.
    final hero = find.byKey(const ValueKey('customer_hero_amount'));
    expect(hero, findsOneWidget);
    final amount = tester.getRect(hero);
    expect(amount.right, closeTo(328, 2));
    // Keyed lookup: planName.tr rewrites digits in Persian, so
    // find.text(raw planName) misses; the taller status card can
    // also push the current-subscription card below the fold.
    final planFinder = find.byKey(
      const ValueKey('customer_current_plan_name'),
    );
    await tester.scrollUntilVisible(planFinder, 200);
    await tester.pump(const Duration(milliseconds: 300));
    expect(planFinder, findsOneWidget);
    final planText = tester.widget<Text>(planFinder);
    expect(planText.maxLines, 1);
    expect(tester.getRect(planFinder).height, lessThan(30));
    expect(tester.takeException(), isNull);
  });

  Customer bare(String id, double opening) => Customer(
    id: id,
    name: 'مشتری $id',
    openingBalance: opening,
    createdAt: DateTime(2026, 12, 1),
  );

  testWidgets('debtor no-sub: rose card, debt actions, no empty sections', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(
        CustomerDetailPage(customer: bare('debtor-1', 260000)),
        fa: true,
        light: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('customer_status_card')), findsOneWidget);
    expect(find.text('بدهکار'), findsOneWidget);
    // Single currency: no redundant breakdown.
    expect(find.text('به تفکیک ارز'), findsNothing);
    // No subscription: no section, no renew; debt receive leads wider.
    expect(find.text('اشتراک فعلی'), findsNothing);
    expect(find.byKey(const ValueKey('customer_renew_action')), findsNothing);
    expect(find.text('دریافت'), findsOneWidget);
    expect(find.text('فروش'), findsOneWidget);
    final receive = tester.getSize(
      find.byKey(const ValueKey('customer_receive_action')),
    );
    final sell = tester.getSize(
      find.byKey(const ValueKey('customer_sell_action')),
    );
    expect(find.text('یادآوری'), findsOneWidget);
    expect(receive.width, closeTo(sell.width, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('settled and creditor no-sub: sell leads, captions honest', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: bare('settled-1', 0)), fa: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('تسویه‌شده'), findsOneWidget);
    expect(find.text('اشتراک فعلی'), findsNothing);
    expect(find.byKey(const ValueKey('customer_renew_action')), findsNothing);
    final sell = tester.getSize(
      find.byKey(const ValueKey('customer_sell_action')),
    );
    final receive = tester.getSize(
      find.byKey(const ValueKey('customer_receive_action')),
    );
    expect(sell.width, closeTo(receive.width, 0.01));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: bare('creditor-1', -50000)), fa: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('بستانکار'), findsOneWidget);
    expect(find.text('به تفکیک ارز'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('multi-currency debtor keeps the breakdown', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final multi = repo.customers.firstWhere(
      (c) => c.name == 'Multi Currency',
    );
    await tester.pumpWidget(
      wrap(CustomerDetailPage(customer: multi), fa: true),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('بدهکار'), findsWidgets);
    expect(find.text('به تفکیک ارز'), findsOneWidget);
    expect(find.byType(TagChip), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('status card survives narrow width and large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(
        CustomerDetailPage(customer: bare('debtor-2', 260000)),
        fa: true,
        textScale: 1.6,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('دریافت'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adjustment button opens balance adjustment sheet', (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      wrap(
        CustomerDetailPage(customer: bare('debtor-720', 720000)),
        fa: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('customer_adjust_pill')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    // Current balance and state, amount prefilled, no change yet so
    // confirm stays disabled. Confirm is never tapped here: saving
    // writes Hive, which widget tests must not do.
    expect(find.textContaining('ماندهٔ فعلی'), findsOneWidget);
    expect(find.text('مانده تغییری نمی‌کند'), findsOneWidget);
    final confirm = find.byKey(const ValueKey('balance_adjustment_confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    final amountField = find.descendant(
      of: find.byKey(const ValueKey('balance_adjustment_amount')),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(amountField).enabled, isTrue);
    expect(tester.widget<TextField>(amountField).controller!.text, '۷۲۰٬۰۰۰');

    // Settled forces zero: amount disabled, preview shows the drop,
    // confirm becomes available.
    await tester.tap(find.text('تسویه‌شده'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('کمتر می‌شود'), findsOneWidget);
    expect(tester.widget<TextField>(amountField).enabled, isFalse);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

    // Raising the debt previews the increase; Persian digits parse.
    await tester.tap(find.text('بدهکار').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(amountField, '۹۰۰۰۰۰');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('بیشتر می‌شود'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adjustment tile names itself, direction, and note', (
    tester,
  ) async {
    final txn = Txn(
      id: 'adj-1',
      kind: TxnKind.adjustment,
      amount: 720000,
      date: DateTime(2026, 12, 17),
      credit: false,
      note: 'Balance adjustment: اشتباه ثبت شده بود',
      createdAt: DateTime(2026, 12, 17),
    );
    await tester.pumpWidget(
      wrap(
        Scaffold(
          body: TxnTile(
            txn: txn,
            categoryName: 'Uncategorized',
            showCustomer: false,
          ),
        ),
        fa: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('اصلاح مانده'), findsOneWidget);
    expect(find.byIcon(Icons.tune_rounded), findsOneWidget);
    expect(find.textContaining('کاهش بدهی'), findsOneWidget);
    expect(find.textContaining('اشتباه ثبت شده بود'), findsOneWidget);
    expect(find.textContaining('۷۲۰٬۰۰۰'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
