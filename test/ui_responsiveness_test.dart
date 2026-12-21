import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/debounce.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/customers_page.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/home_shell.dart';
import 'package:poolland/ui/transactions_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';
import 'package:poolland/ui/widgets/ledger_nav_bar.dart';
import 'package:provider/provider.dart';

/// Phase 1 responsiveness work: debounced search, lazily mounted tabs, and the
/// debounce helper itself.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Debouncer', () {
    testWidgets('runs only after the pause', (tester) async {
      final debouncer = Debouncer(duration: const Duration(milliseconds: 200));
      addTearDown(debouncer.dispose);
      var calls = 0;

      debouncer.run(() => calls++);
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, 0, reason: 'must not fire while the user is still typing');

      await tester.pump(const Duration(milliseconds: 150));
      expect(calls, 1);
    });

    testWidgets('collapses a burst of calls into one', (tester) async {
      final debouncer = Debouncer(duration: const Duration(milliseconds: 200));
      addTearDown(debouncer.dispose);
      var calls = 0;

      for (var i = 0; i < 6; i++) {
        debouncer.run(() => calls++);
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(calls, 0);

      await tester.pump(const Duration(milliseconds: 250));
      expect(calls, 1, reason: 'a burst of keystrokes must cause one update');
    });

    testWidgets('cancel and dispose drop a pending call', (tester) async {
      final cancelled = Debouncer(
        duration: const Duration(milliseconds: 100),
      );
      final disposed = Debouncer(duration: const Duration(milliseconds: 100));
      var calls = 0;

      cancelled.run(() => calls++);
      cancelled.cancel();
      disposed.run(() => calls++);
      disposed.dispose();

      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, 0);
    });
  });

  group('HomeShell lazy tabs', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_lazy');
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

    Widget wrapShell() {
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
          home: const HomeShell(),
        ),
      );
    }

    Future<void> settleShell(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> tapTab(WidgetTester tester, int index) async {
      final rect = tester.getRect(find.byType(LedgerNavBar));
      await tester.tapAt(
        Offset(rect.left + rect.width * (index + 0.5) / 4, rect.center.dy),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('builds only the tab that is open', (tester) async {
      await tester.pumpWidget(wrapShell());
      await settleShell(tester);

      // The first tab is open, so its page is mounted...
      expect(find.byType(DashboardPage), findsOneWidget);
      // ...while tabs that were never opened are not in the tree at all,
      // offstage or otherwise.
      expect(find.byType(CustomersPage, skipOffstage: false), findsNothing);
      expect(find.byType(TransactionsPage, skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);

      // Opening another tab mounts that page.
      await tapTab(tester, 1);
      expect(find.byType(CustomersPage), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tapTab(tester, 2);
      expect(find.byType(TransactionsPage), findsOneWidget);
      // An opened tab stays mounted after switching away, so its scroll
      // position and filters survive. IndexedStack keeps it offstage, so the
      // finder has to look past the visible tab to see it.
      expect(
        find.byType(CustomersPage, skipOffstage: false),
        findsOneWidget,
        reason: 'an opened tab must stay mounted after switching away',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('CustomersPage search', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_search');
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

    test('customer avatar initials and colour are stable', () {
      expect(CustomerAvatar.initialsOf('Alex Morgan'), 'A');
      // Single first letter, except ا-names keep two letters: a lone
      // ا reads as Latin I, and ا never joins forward («اب»).
      expect(CustomerAvatar.initialsOf('ابوالفضل رحمت'), 'اب');
      expect(CustomerAvatar.initialsOf('علیرضا کشاورز'), 'ع');
      expect(CustomerAvatar.initialsOf('کریمی ایران ۶۳'), 'ک');
      expect(CustomerAvatar.initialsOf('DR Teli Taghavi'), 'D');
      expect(CustomerAvatar.initialsOf('  '), '؟');
      expect(
        CustomerAvatar.colorOf('Alex Morgan'),
        CustomerAvatar.colorOf('Alex Morgan'),
      );
    });

    testWidgets('summary pills equal height, chips one system', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const CustomersPage()));
      await tester.pumpAndSettle();
      final debtors = tester.getSize(
        find.byKey(const ValueKey('customer_summary_Debtors')),
      );
      final creditors = tester.getSize(
        find.byKey(const ValueKey('customer_summary_Creditors')),
      );
      expect(debtors.height, closeTo(creditors.height, 0.01));
      expect(
        find.byKey(const ValueKey('customer_summary_amount_Debtors')),
        findsOneWidget,
      );
      // Summary number is forced LTR so a Persian decimal never
      // renders reversed; row subtitles shrink instead of
      // ellipsizing the expiry date.
      final amountText = tester.widget<Text>(
        find.byKey(const ValueKey('customer_summary_amount_Debtors')),
      );
      expect(amountText.textDirection, TextDirection.ltr);
      final subtitles = tester.widgetList<Text>(
        find.byKey(const ValueKey('customer_subtitle')),
      );
      expect(subtitles, isNotEmpty);
      for (final subtitle in subtitles) {
        expect(subtitle.softWrap, isFalse);
        expect(subtitle.overflow, isNot(TextOverflow.ellipsis));
      }
      // Single-letter avatars.
      expect(find.text('A'), findsWidgets);
      // Open filters: filter + sort chips share one chip system and
      // no duplicate active-filter pill appears.
      await tester.tap(find.byType(FilterToggleButton));
      await tester.pumpAndSettle();
      expect(find.byType(FilterPill), findsNothing);
      final chipHeights = tester
          .widgetList<AppChoiceChip>(find.byType(AppChoiceChip))
          .length;
      expect(chipHeights, 4);
      final firstChip = tester.getSize(find.byType(AppChoiceChip).first);
      final lastChip = tester.getSize(find.byType(AppChoiceChip).last);
      expect(firstChip.height, closeTo(lastChip.height, 0.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets('filter count badge clears the sliders icon', (tester) async {
      await tester.pumpWidget(
        wrap(
          FilterToggleButton(
            activeCount: 1,
            expanded: false,
            onPressed: () {},
          ),
        ),
      );
      await tester.pump();
      final badge = tester.getRect(
        find.byKey(const ValueKey('filter_count_badge')),
      );
      final icon = tester.getRect(find.byIcon(Icons.tune_rounded));
      expect(badge.overlaps(icon), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('filters after the typing pause, not on every keystroke', (
      tester,
    ) async {
      await tester.pumpWidget(wrap(const CustomersPage()));
      await tester.pumpAndSettle();
      expect(repo.customers, isNotEmpty);

      await tester.enterText(find.byType(TextField), 'no-such-customer');

      // Right after typing the list has not been re-filtered yet.
      await tester.pump();
      expect(find.text('No items found'), findsNothing);

      // Once typing stops, the filter is applied.
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('No items found'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
