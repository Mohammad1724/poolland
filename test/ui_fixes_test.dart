import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/persian_text.dart';
import 'package:poolland/data/dashboard_layout.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/customer_detail_page.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/forms/contact_edit_page.dart';
import 'package:poolland/ui/home_shell.dart';
import 'package:poolland/ui/reports_page.dart';
import 'package:poolland/ui/settings_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/transactions_page.dart';
import 'package:poolland/ui/widgets/widgets.dart';
import 'package:provider/provider.dart';

/// Regression tests for the UI/performance review fixes (fix/ui).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('dashboard reorder (onReorderItem)', () {
    test('movedTo takes the final index reported by onReorderItem', () {
      final layout = DashboardLayout.defaults(TxnScope.personal);
      final first = layout.order[0];
      // Dragging the first row down to the third position: onReorderItem
      // reports newIndex 2 (already adjusted for the removal).
      final moved = layout.movedTo(0, 2);
      expect(moved.order[2], first);
      expect(moved.order.length, layout.order.length);
      // The old moved() read the same 2 as a pre-removal slot and landed
      // one row short.
      expect(layout.moved(0, 2).order[1], first);
    });

    test('movedTo up, to the ends, and in place', () {
      final layout = DashboardLayout.defaults(TxnScope.business);
      final last = layout.order.length - 1;
      expect(layout.movedTo(last, 0).order.first, layout.order[last]);
      expect(layout.movedTo(0, last).order.last, layout.order[0]);
      expect(layout.movedTo(1, 1).order, layout.order);
      // Every final index matches a plain remove + insert.
      for (var from = 0; from <= last; from++) {
        for (var to = 0; to <= last; to++) {
          final expected = [...layout.order];
          expected.insert(to, expected.removeAt(from));
          expect(layout.movedTo(from, to).order, expected, reason: '$from→$to');
        }
      }
    });

    test('the layout editor uses onReorderItem, not onReorder', () {
      final source = File('lib/ui/dashboard_page.dart').readAsStringSync();
      expect(source, contains('onReorderItem: (oldIndex, newIndex)'));
      expect(source, contains('layout.movedTo(oldIndex, newIndex)'));
      expect(source, isNot(contains('onReorder: (')));
    });
  });

  group('Blu Bank note matching', () {
    test('matches only the bank name as a whole word', () {
      for (final note in [
        'واریز بلوبانک',
        'بلو بانک',
        'بلو‌بانک',
        'Blu Bank transfer',
        'from blubank',
      ]) {
        expect(noteMentionsBluBank(note), isTrue, reason: note);
      }
      for (final note in [
        'خرید تابلو',
        'بلوک ۳',
        'بلوز زنانه',
        'blue shirt',
        'blu',
        'بلو',
      ]) {
        expect(noteMentionsBluBank(note), isFalse, reason: note);
      }
    });
  });

  group('Persian search and sort', () {
    test('fold matches Arabic letter variants, ZWNJ and digits', () {
      expect(PersianText.fold('علي'), PersianText.fold('علی'));
      expect(PersianText.fold('كاظم'), PersianText.fold('کاظم'));
      expect(PersianText.fold('می‌خواهم'), PersianText.fold('میخواهم'));
      expect(PersianText.fold('۰۹۱۲'), '0912');
      expect(PersianText.fold('Ali REZAEI').contains('rezaei'), isTrue);
    });

    test('compare follows the Persian alphabet (پ چ ژ گ)', () {
      final names = ['یاسر', 'گلناز', 'ژاله', 'چکاوک', 'پریا', 'آرش', 'بهار'];
      names.sort(PersianText.compare);
      expect(names, ['آرش', 'بهار', 'پریا', 'چکاوک', 'ژاله', 'گلناز', 'یاسر']);
      // Code-point order put پ (U+067E) after و and گ (U+06AF) after ن.
      final raw = ['وحید', 'پریا']..sort();
      expect(raw.first, 'وحید');
      expect(PersianText.compare('پریا', 'وحید'), lessThan(0));
      expect(PersianText.compare('گلناز', 'نرگس'), lessThan(0));
      expect(PersianText.compare('علي', 'علی'), isNot(0)); // stable tie-break
      expect(PersianText.compare('كيان', 'گلناز'), lessThan(0));
    });
  });

  group('settings dialog validation', () {
    test('amounts must parse and be non-negative', () {
      expect(validSettingsAmount('abc'), isNull);
      expect(validSettingsAmount(''), isNull);
      expect(validSettingsAmount('-5000'), isNull);
      expect(validSettingsAmount('1,500,000'), 1500000);
      expect(validSettingsAmount('۲۵۰٬۰۰۰'), 250000);
      expect(validSettingsAmount('0'), 0);
    });

    test('opening cash may be negative where allowed', () {
      // Regression: the numeric-dialog validation refused a negative
      // opening balance, so an overdrawn account could not be saved
      // (or an existing negative balance even re-saved).
      expect(validSettingsAmount('-5000', allowNegative: true), -5000);
      expect(validSettingsAmount('-۲۵۰٬۰۰۰', allowNegative: true), -250000);
      expect(validSettingsAmount('0', allowNegative: true), 0);
      expect(validSettingsAmount('-', allowNegative: true), isNull);
      expect(validSettingsAmount('--5000', allowNegative: true), isNull);
      expect(validSettingsAmount('abc', allowNegative: true), isNull);
    });

    testWidgets('signed AmountField keeps the minus, unsigned strips it', (
      tester,
    ) async {
      AppLocalization.languageCode = 'en';
      final signed = TextEditingController();
      final unsigned = TextEditingController();
      addTearDown(signed.dispose);
      addTearDown(unsigned.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                AmountField(
                  controller: signed,
                  allowNegative: true,
                  livePreview: false,
                ),
                AmountField(controller: unsigned, livePreview: false),
              ],
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, '-400000');
      await tester.enterText(find.byType(TextField).last, '-400000');
      await tester.pump();
      expect(signed.text, '-400000');
      expect(unsigned.text, '400000');
      expect(tester.takeException(), isNull);
    });

    test('day counts must be whole numbers in range', () {
      expect(validSettingsInt('abc'), isNull);
      expect(validSettingsInt('-1'), isNull);
      expect(validSettingsInt('2.5'), isNull);
      expect(validSettingsInt('61'), isNull);
      expect(validSettingsInt('۷'), 7);
      expect(validSettingsInt('0'), 0);
      expect(validSettingsInt('60'), 60);
    });
  });

  group('app root', () {
    final app = File('lib/app.dart').readAsStringSync();

    test('quick-SMS opener claims the sheet before importing', () {
      final start = app.indexOf('void _maybeOpenQuickSms()');
      final end = app.indexOf('Future<void> _presentQuickSms(');
      final body = app.substring(start, end);
      final claim = body.indexOf('_quickSmsOpen = true');
      final import = body.indexOf('_repo.importInboxSms(');
      expect(claim, greaterThan(0));
      expect(import, greaterThan(claim));
      expect('_quickSmsOpen = true'.allMatches(body).length, 1);
    });

    test('quick-SMS guard resets on import and presentation errors', () {
      // Regression: the re-entrancy flag had no error path, so one
      // failure left it set and no notification sheet opened again
      // for the rest of the session.
      final maybeStart = app.indexOf('void _maybeOpenQuickSms()');
      final presentStart = app.indexOf('Future<void> _presentQuickSms(');
      final finishStart = app.indexOf('void _finishQuickSms(');
      final maybeBody = app.substring(maybeStart, presentStart);
      expect(maybeBody, contains('catch (_)'));
      expect(maybeBody, contains('_quickSmsOpen = false'));
      final presentBody = app.substring(presentStart, finishStart);
      expect(presentBody, contains('finally'));
      expect(
        presentBody.indexOf('_quickSmsOpen = false'),
        greaterThan(presentBody.indexOf('finally')),
      );
      // A missing overlay is a handled path, not a throw.
      expect(presentBody, isNot(contains('overlay!')));
    });

    test('building MaterialApp no longer mutates the global language', () {
      final start = app.indexOf('MaterialApp _materialApp(');
      final end = app.indexOf('class _StartupLoading');
      expect(
        app.substring(start, end),
        isNot(contains('AppLocalization.languageCode =')),
      );
      expect(app, isNot(contains('Consumer<AppRepository>')));
    });
  });

  group('with a repository', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_ui_fixes');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.loadDemoData();
    });

    tearDown(() async {
      await store.close();
      await tmp.delete(recursive: true);
    });

    test('addTxns saves a credit sale and its payment in one go', () async {
      final customer = repo.activeCustomers.first;
      var notifications = 0;
      void count() => notifications++;
      repo.addListener(count);
      final before = repo.transactions.length;
      final sale = repo.buildTxn(
        kind: TxnKind.income,
        amount: 500000,
        currency: 'IRT',
        date: DateTime(2026, 12, 1),
        customerId: customer.id,
        credit: true,
      );
      final cash = repo.buildTxn(
        kind: TxnKind.receive,
        amount: 200000,
        currency: 'IRT',
        date: DateTime(2026, 12, 1),
        customerId: customer.id,
      );
      await repo.addTxns([sale, cash]);
      repo.removeListener(count);
      expect(notifications, 1);
      expect(repo.transactions.length, before + 2);
      expect(store.transactions.containsKey(sale.id), isTrue);
      expect(store.transactions.containsKey(cash.id), isTrue);
    });

    test('customer transactions are cached per ledger list', () async {
      final customer = repo.activeCustomers.firstWhere(
        (c) => repo.txnsOfCustomer(c.id).isNotEmpty,
      );
      final cached = customerTxnsCached(repo, customer.id);
      expect(
        cached.map((t) => t.id).toSet(),
        Ledger.forCustomer(repo.businessTxns, customer.id)
            .map((t) => t.id)
            .toSet(),
      );
      for (var i = 1; i < cached.length; i++) {
        expect(cached[i - 1].date.isBefore(cached[i].date), isFalse);
      }
      // A new transaction replaces the list, so the cache follows it.
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.receive,
          amount: 1000,
          currency: 'IRT',
          date: DateTime(2030, 1, 1),
          customerId: customer.id,
        ),
      );
      final updated = customerTxnsCached(repo, customer.id);
      expect(updated.length, cached.length + 1);
      expect(updated.first.date, DateTime(2030, 1, 1));
    });

    Widget wrap(Widget child) {
      AppLocalization.languageCode = 'en';
      return ChangeNotifierProvider<AppRepository>.value(
        value: repo,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en'), Locale('fa')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: child,
        ),
      );
    }

    testWidgets('a hidden tab does not rebuild on repository changes', (
      tester,
    ) async {
      var builds = 0;
      final active = ValueNotifier<bool>(false);
      final watcher = Builder(
        builder: (context) {
          context.watch<AppRepository>();
          builds++;
          return const SizedBox();
        },
      );
      await tester.pumpWidget(
        wrap(
          ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, isActive, child) =>
                HiddenTabRepoGate(active: isActive, child: child!),
            child: watcher,
          ),
        ),
      );
      expect(builds, 1);

      // Hidden: changes are only remembered.
      repo.setScopeFilter(TxnScope.personal);
      repo.setScopeFilter(TxnScope.business);
      await tester.pump();
      expect(builds, 1);

      // Shown again: one catch-up rebuild.
      active.value = true;
      await tester.pump();
      expect(builds, 2);

      // Active: rebuilds on every change, like a plain watch.
      repo.setScopeFilter(null);
      await tester.pump();
      expect(builds, 3);

      // Hidden with nothing changed: showing it costs no rebuild.
      active.value = false;
      await tester.pump();
      active.value = true;
      await tester.pump();
      expect(builds, 3);
    });

    testWidgets('dashboard builds only the visible scope while idle', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(Scaffold(body: DashboardPage(onNavigate: (_) {}))),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(
          const ValueKey('dashboard_scope_personal'),
          skipOffstage: false,
        ),
        findsOneWidget,
      );
      // The hidden Business page is not built (it used to be laid out
      // offstage on every rebuild).
      expect(
        find.byKey(
          const ValueKey('dashboard_scope_business'),
          skipOffstage: false,
        ),
        findsNothing,
      );
      // Switching builds it on demand.
      await tester.tap(find.text('Business'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('dashboard_scope_business')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('customer detail builds transaction rows a page at a time', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final customer = repo.activeCustomers.first;
      // 45 rows, written outside the fake-async zone.
      await tester.runAsync(() async {
        await repo.addTxns([
          for (var i = 0; i < 45; i++)
            repo.buildTxn(
              kind: TxnKind.receive,
              amount: 1000.0 + i,
              currency: 'IRT',
              date: DateTime(2026, 1, 1).add(Duration(days: i)),
              customerId: customer.id,
            ),
        ]);
      });
      final total = customerTxnsCached(repo, customer.id).length;
      expect(total, greaterThan(30));
      await tester.pumpWidget(
        wrap(Theme(
          data: AppTheme.light(),
          child: CustomerDetailPage(customer: customer),
        )),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Transactions'));
      await tester.pumpAndSettle();
      final showMore = find.byKey(const ValueKey('customer_txns_show_more'));
      expect(showMore, findsOneWidget);
      // 30 rows built, not all of them.
      expect(find.byType(TxnTile).evaluate().length, 30);
      expect(
        find.descendant(of: showMore, matching: find.textContaining('Show more')),
        findsOneWidget,
      );
      tester.widget<TextButton>(showMore).onPressed!();
      await tester.pumpAndSettle();
      expect(
        find.byType(TxnTile).evaluate().length,
        total < 60 ? total : 60,
      );
      if (total > 60) {
        expect(showMore, findsOneWidget);
      } else {
        expect(showMore, findsNothing);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('all-month search replaces the month-only totals', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const Scaffold(body: TransactionsPage())));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('txn_month_income')), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'a');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('txn_month_income')), findsNothing);
      expect(find.byKey(const ValueKey('txn_all_months_note')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('contact form asks before discarding typed changes', (
      tester,
    ) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ChangeNotifierProvider<AppRepository>.value(
          value: repo,
          child: MaterialApp(
            navigatorKey: navKey,
            locale: const Locale('en'),
            supportedLocales: const [Locale('en'), Locale('fa')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: const Scaffold(body: Text('home')),
          ),
        ),
      );
      AppLocalization.languageCode = 'en';

      // Untouched: back leaves at once.
      navKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const ContactEditPage()),
      );
      await tester.pumpAndSettle();
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.text('home'), findsOneWidget);
      expect(find.byType(ContactEditPage), findsNothing);

      // Typed a name: back asks first.
      navKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const ContactEditPage()),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'New person');
      await tester.pump();
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);

      // Keep editing: still on the form.
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(find.byType(ContactEditPage), findsOneWidget);

      // Discard: leaves.
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.byType(ContactEditPage), findsNothing);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('negative opening cash balance can be edited and saved', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => repo.updateSettings(
          repo.settings.copyWith(openingCash: -250000),
        ),
      );
      await tester.pumpWidget(wrap(const SettingsPage()));
      await tester.pump(const Duration(milliseconds: 300));
      // Open the dialog in the real zone too: _editAmount awaits the
      // dialog and then the Hive save, so the whole chain must start
      // outside FakeAsync or the write strands and tearDown hangs.
      await tester.runAsync(() async {
        await tester.tap(find.text('Opening cash balance'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      final save = find.descendant(
        of: dialog,
        matching: find.widgetWithText(FilledButton, 'Save'),
      );
      // The existing negative value itself is saveable again (Save
      // used to stay disabled on it).
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

      // And a newly typed negative amount keeps its sign and saves.
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        '-400000',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      // Tap Save in the real zone: the handler writes settings to
      // Hive, and a write started from the FakeAsync zone strands
      // its continuations there and hangs store.close() in tearDown
      // (same trap record_sales_test's tapReal documents).
      await tester.runAsync(() async {
        await tester.tap(save);
        for (var i = 0; i < 100 && repo.settings.openingCash != -400000; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Flush the settings write in the real zone so tearDown's
      // store.close() does not wait on it forever.
      await tester.runAsync(() => store.meta.flush());
      await tester.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(repo.settings.openingCash, -400000);
      expect(tester.takeException(), isNull);
    });
  });
}
