import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Widget wrap(Widget child, {bool fa = false, double textScale = 1}) {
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
        theme: AppTheme.dark(),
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
    expect(find.text('Receive'), findsOneWidget);
    expect(find.text('Sale'), findsOneWidget);
    expect(find.text('Renew'), findsOneWidget);
    expect(find.text('Current subscription'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Previous subscriptions'), findsOneWidget);
    expect(find.text('Transactions'), findsOneWidget);
    expect(find.text('12-month summary'), findsOneWidget);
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

  testWidgets('TagChip ellipsizes in bounded slots, natural in rows', (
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
    expect(find.textContaining('فروش:'), findsOneWidget);
    expect(find.textContaining('نامحدود تک کاربره'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty history hidden, summary spaced, sale icon family', (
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
    // No «۰ مورد» cards opening to nothing; summary always present,
    // with real spaces around ۱۲.
    expect(find.byKey(const ValueKey('customer_previous_subs')), findsNothing);
    expect(find.byKey(const ValueKey('customer_transactions')), findsNothing);
    expect(find.text('خلاصهٔ ۱۲ ماهه'), findsOneWidget);
    expect(find.byIcon(Icons.local_offer_outlined), findsOneWidget);
    expect(find.byIcon(Icons.vpn_key_rounded), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('balance hugs far edge, plan name one shrinking line', (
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
    // RTL: far edge is the left; page 16 + card 16 padding.
    final amount = tester.getRect(find.byType(MoneyText).first);
    expect(amount.left, closeTo(32, 2));
    final plan = repo.subsOfCustomer(customer.id).first.planName;
    final planText = tester.widget<Text>(find.text(plan).first);
    expect(planText.maxLines, 1);
    expect(tester.getRect(find.text(plan).first).height, lessThan(30));
    expect(tester.takeException(), isNull);
  });
}
