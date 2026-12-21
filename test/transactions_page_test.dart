import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/ui/widgets/widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppLocalization.languageCode = 'fa');

  Widget wrap(Widget child) => MaterialApp(
    locale: const Locale('fa'),
    supportedLocales: const [Locale('en'), Locale('fa')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: child),
  );

  Txn txn(TxnKind kind, {bool credit = false, String note = ''}) => Txn(
    id: 't-${kind.name}-$credit',
    kind: kind,
    amount: 440000,
    date: DateTime(2026, 12, 17),
    credit: credit,
    note: note,
    createdAt: DateTime(2026, 12, 17),
  );

  testWidgets('credit sale row: chip, no date, no redundant note prefix', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        TxnTile(
          txn: txn(
            TxnKind.income,
            credit: true,
            note: 'تمدید: ۲ ماهه ۵۰ گیگ',
          ),
          categoryName: 'تمدید اشتراک',
          customerName: 'محمد رمضانی',
          showDate: false,
          compactSubtitle: true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('txn_credit_chip')), findsOneWidget);
    expect(find.byIcon(Icons.receipt_long_outlined), findsOneWidget);
    expect(find.textContaining('تمدید:'), findsNothing);
    expect(find.textContaining('محمد رمضانی'), findsOneWidget);
    expect(find.textContaining('۲ ماهه ۵۰ گیگ'), findsOneWidget);
    expect(find.textContaining('۱۴۰۵'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('credit sale row never overflows at narrow width, large text', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: SizedBox(
            width: 260,
            child: TxnTile(
              txn: txn(
                TxnKind.income,
                credit: true,
                note: 'تمدید: ۲ ماهه ۵۰ گیگ',
              ),
              categoryName: 'تمدید اشتراک',
              customerName: 'محمد رمضانی',
              showDate: false,
              compactSubtitle: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('txn_credit_chip')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cash payment row has no credit chip', (tester) async {
    await tester.pumpWidget(
      wrap(
        TxnTile(
          txn: txn(TxnKind.receive, note: 'پرداخت برای ۲ ماهه ۵۰ گیگ'),
          categoryName: 'تمدید اشتراک',
          customerName: 'محمد رمضانی',
          showDate: false,
          compactSubtitle: true,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('txn_credit_chip')), findsNothing);
    expect(find.textContaining('پرداخت برای'), findsNothing);
    expect(find.textContaining('۲ ماهه ۵۰ گیگ'), findsOneWidget);
  });

  testWidgets('swipe panel and row surface are opaque', (tester) async {
    await tester.pumpWidget(
      wrap(
        SwipeActions(
          actions: [
            SwipeAction(
              icon: Icons.edit_rounded,
              label: 'Edit',
              color: Colors.teal,
              onTap: () {},
            ),
          ],
          child: const ListTile(title: Text('row')),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final panel = tester.widget<Material>(
      find.byKey(const ValueKey('swipe_actions_panel')),
    );
    expect(panel.color!.a, 1);
  });

  testWidgets('amount preview hides once digits are grouped', (tester) async {
    final controller = TextEditingController(text: '90,000');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      wrap(AmountField(controller: controller, label: 'Amount')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('='), findsNothing);
    controller.text = '90000';
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('='), findsOneWidget);
  });
}
