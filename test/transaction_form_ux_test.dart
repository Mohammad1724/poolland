import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/forms/transaction_edit_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

/// UX contract tests for the redesigned transaction entry form.
///
/// The form is built around speed: one line of kind tiles, a full-width
/// auto-focused amount, a "Today" date pill, and one-tap chip rows for the
/// recent entries, the frequent contacts and the categories. These tests
/// pin that behavior down.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_txnform');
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

  Finder amountField() => find.widgetWithText(TextField, 'Amount');

  Finder recordButton() => find.descendant(
    of: find.byType(FormActionBar),
    matching: find.byType(FilledButton),
  );

  /// The form's main list. The kind strip is a second, inner ListView, so
  /// address the outer one explicitly: it is the first ListView in the tree.
  Finder formScrollable() => find
      .descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      )
      .first;

  testWidgets('all five kind tiles render in one line', (tester) async {
    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    for (final label in ['Income', 'Expense', 'Receive', 'Refund', 'Paid out']) {
      expect(find.text(label), findsOneWidget, reason: '$label tile missing');
    }
    // Balance corrections are created from the customer sheet only,
    // never picked manually here.
    expect(find.text('Balance adjustment'), findsNothing);
  });

  testWidgets('editing an adjustment keeps kind and direction', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final customer = repo.customers.first;
    final adjustment = Txn(
      id: 'adj-edit-1',
      kind: TxnKind.adjustment,
      amount: 720000,
      date: DateTime(2026, 12, 17),
      customerId: customer.id,
      credit: false,
      note: 'Balance adjustment',
      createdAt: DateTime(2026, 12, 17),
    );
    await tester.pumpWidget(
      wrap(TransactionEditPage(existing: adjustment)),
    );
    await tester.pumpAndSettle();

    // Its own tile alone, direction choice visible, no scope slide
    // that could rewrite it into a personal expense. Saving is not
    // tapped: widget tests never write Hive.
    // The label also appears in the note field and kind tile, so scope
    // the title assertion to the AppBar.
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Balance adjustment'),
      ),
      findsOneWidget,
    );
    expect(find.text('Income'), findsNothing);
    expect(find.text('Debt decreased'), findsOneWidget);
    expect(find.text('Debt increased'), findsOneWidget);
    expect(find.byKey(const ValueKey('txn_scope_switcher')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the date reads Today until it is changed', (tester) async {
    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Today'), findsOneWidget);
    // And the currency picker sits on the same compact row.
    expect(find.text('Currency'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the record button mirrors the entered amount', (tester) async {
    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    // Nothing typed: the plain label and a disabled button.
    expect(find.text('Record'), findsOneWidget);
    expect(tester.widget<FilledButton>(recordButton()).onPressed, isNull);

    await tester.enterText(amountField(), '12345');
    await tester.pump();
    expect(find.textContaining('Record 12,345'), findsOneWidget);
    expect(find.text('Record'), findsNothing);
    expect(tester.widget<FilledButton>(recordButton()).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a recent chip repeats the whole entry in one tap', (
    tester,
  ) async {
    final target = repo.recentDistinctTxns(4).first;
    final customer = repo.customerById(target.customerId);

    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    // No contact is selected before the repeat.
    expect(find.byType(MoneyText), findsNothing);

    // The strip chip is the first "name · amount" label on the page.
    await tester.tap(find.textContaining(' · ').first);
    await tester.pumpAndSettle();

    final amount = tester.widget<TextField>(amountField());
    // Demo amounts can carry a fractional part (and vary by date), while
    // the field is formatted to the currency's precision. Compare within
    // half a unit instead of requiring the unrounded source amount.
    expect(
      parseAmount(amount.controller!.text),
      closeTo(target.amount, 0.5),
    );

    // The description sits at the bottom of the lazy list; bring it into
    // view before reading it.
    await tester.scrollUntilVisible(
      find.byType(AppTextField),
      200,
      scrollable: formScrollable(),
    );
    final note = tester.widget<AppTextField>(find.byType(AppTextField));
    expect(note.controller.text, target.note);

    // A business entry with a contact brings the live balance card, and a
    // category kind brings the cash/credit control with it.
    final hasBusinessCustomer =
        target.customerId != null && target.scope == TxnScope.business;
    if (hasBusinessCustomer) {
      expect(customer, isNotNull);
      await tester.scrollUntilVisible(
        find.byType(MoneyText),
        200,
        scrollable: formScrollable(),
      );
      expect(find.byType(MoneyText), findsOneWidget);
      final categoryKind =
          target.kind == TxnKind.income || target.kind == TxnKind.expense;
      if (categoryKind) {
        await tester.scrollUntilVisible(
          find.text('Credit'),
          200,
          scrollable: formScrollable(),
        );
        expect(find.text('Cash'), findsOneWidget);
        expect(find.text('Credit'), findsOneWidget);
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('contact selector opens picker sheet and clears with one tap', (
    tester,
  ) async {
    final first = repo.topCustomers(limit: 4).first;

    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MoneyText), findsNothing);

    final contactBtn = find.byKey(const ValueKey('contact_selector_button'));
    await tester.scrollUntilVisible(
      contactBtn,
      200,
      scrollable: formScrollable(),
    );
    await tester.tap(contactBtn);
    await tester.pumpAndSettle();

    // The contact picker sheet opens and lists customers.
    expect(find.text('Select contact'), findsOneWidget);
    await tester.tap(find.text(first.name).first);
    await tester.pumpAndSettle();

    // The live balance appears next to the selected contact.
    await tester.scrollUntilVisible(
      find.byType(MoneyText),
      200,
      scrollable: formScrollable(),
    );
    expect(find.byType(MoneyText), findsOneWidget);

    // Tapping the clear button on the contact selector clears it in one tap.
    final clearBtn = find.byKey(const ValueKey('clear_contact_button'));
    await tester.scrollUntilVisible(
      clearBtn,
      200,
      scrollable: formScrollable(),
    );
    await tester.tap(clearBtn);
    await tester.pumpAndSettle();
    expect(find.byType(MoneyText), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cash and credit explain themselves as the amount changes', (
    tester,
  ) async {
    final first = repo.topCustomers(limit: 4).first;

    await tester.pumpWidget(
      wrap(const TransactionEditPage(autofocusAmount: false)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(amountField(), '2000000');
    await tester.pump();

    final contactBtn = find.byKey(const ValueKey('contact_selector_button'));
    await tester.scrollUntilVisible(
      contactBtn,
      200,
      scrollable: formScrollable(),
    );
    await tester.tap(contactBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.text(first.name).first);
    await tester.pumpAndSettle();

    // Selecting a contact inserts the cash/credit section mid-list; the
    // form scrolls it into view, so it is reachable here.
    // Scroll to the hint itself: it sits below the segmented control
    // and can fall outside the list's cache extent when only the
    // 'Credit' segment has been scrolled into view.
    await tester.scrollUntilVisible(
      find.text('Cash goes into the box.'),
      200,
      scrollable: formScrollable(),
    );
    // Cash is the default and says where the money lands.
    expect(find.text('Cash goes into the box.'), findsOneWidget);

    await tester.tap(find.text('Credit'));
    await tester.pumpAndSettle();
    // The settled-now field appears with the amount still outstanding.
    expect(
      find.widgetWithText(TextField, 'Cash received now'),
      findsOneWidget,
    );
    expect(find.textContaining('customer debt'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.widgetWithText(TextField, 'Cash received now'),
      200,
      scrollable: formScrollable(),
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Cash received now'),
      '2000000',
    );
    await tester.pumpAndSettle();
    expect(find.text('Paid in full'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the category field opens a searchable list', (tester) async {
    await tester.pumpWidget(
      wrap(
        const TransactionEditPage(
          initialKind: TxnKind.expense,
          autofocusAmount: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The «به حساب» ("To account") button shows the current selection.
    expect(find.text('Category'), findsOneWidget);

    // Open the hierarchical category -> subcategory picker.
    await tester.tap(find.text('Category'));
    await tester.pumpAndSettle();

    expect(find.text('Category name...'), findsOneWidget);

    // Searching narrows the list to the one category the name matches.
    final searchField = find.ancestor(
      of: find.text('Category name...'),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchField, 'Advertising');
    await tester.pumpAndSettle();
    final onlyTile = find.byType(ListTile);
    expect(onlyTile, findsOneWidget);
    expect(
      find.descendant(
        of: onlyTile,
        matching: find.text('Advertising and marketing'),
      ),
      findsOneWidget,
    );

    // Pick it — the sheet closes and the «به حساب» button shows the new selection.
    await tester.tap(onlyTile);
    await tester.pumpAndSettle();
    expect(find.text('Advertising and marketing'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a payable payment refuses to save without a contact', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(
        const TransactionEditPage(
          initialKind: TxnKind.payablePayment,
          autofocusAmount: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(amountField(), '5000');
    await tester.pump();
    await tester.tap(recordButton());
    await tester.pumpAndSettle();

    expect(find.text('Select a contact for this payment'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal scope hides the contact section', (tester) async {
    await tester.pumpWidget(
      wrap(
        const TransactionEditPage(
          initialKind: TxnKind.income,
          initialScope: TxnScope.personal,
          autofocusAmount: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Customer (optional)'), findsNothing);
    // Personal categories are offered instead via the «از حساب» ("From account")
    // selector (Salary is the seeded default).
    expect(find.text('Category'), findsOneWidget);
    expect(find.text('Salary'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
