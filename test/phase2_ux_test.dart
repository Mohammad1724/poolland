import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/customers_page.dart';
import 'package:poolland/ui/forms/sell_subscription_page.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/dashboard_page.dart';
import 'package:poolland/ui/home_shell.dart';
import 'package:poolland/ui/subscriptions_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';
import 'package:provider/provider.dart';

/// Phase 2 UX tests: collapsible filters, filter pills, collapsible cards, and
/// the floating action button that hides while scrolling down.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_phase2');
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

  Widget app(Widget home) {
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
        home: home,
      ),
    );
  }

  Widget wrap(Widget child) => app(Scaffold(body: child));

  group('CollapsibleCard', () {
    testWidgets('keeps the header and summary visible while collapsed', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          ListView(
            children: [
              CollapsibleCard(
                title: 'Last 6 months',
                summary: const Text('123'),
                child: const SizedBox(height: 100, child: Text('chart body')),
              ),
            ],
          ),
        ),
      );

      // Collapsed by default: the key figure is visible, the body is not.
      expect(find.text('Last 6 months'), findsOneWidget);
      expect(find.text('123'), findsOneWidget);
      expect(find.text('chart body'), findsNothing);

      await tester.tap(find.text('Last 6 months'));
      await tester.pumpAndSettle();
      expect(find.text('chart body'), findsOneWidget);

      await tester.tap(find.text('Last 6 months'));
      await tester.pumpAndSettle();
      expect(find.text('chart body'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('can start expanded', (tester) async {
      await tester.pumpWidget(
        wrap(
          ListView(
            children: [
              CollapsibleCard(
                title: 'Trend',
                initiallyExpanded: true,
                child: const SizedBox(height: 50, child: Text('visible body')),
              ),
            ],
          ),
        ),
      );

      expect(find.text('visible body'), findsOneWidget);
    });
  });

  group('customers page filters', () {
    testWidgets('chips are tucked behind the filter button', (tester) async {
      await tester.pumpWidget(wrap(const CustomersPage()));
      await tester.pumpAndSettle();

      // Collapsed: search field plus the filter button, no chips.
      expect(find.byType(FilterToggleButton), findsOneWidget);
      expect(find.byType(AppChoiceChip), findsNothing);

      await tester.tap(find.byType(FilterToggleButton));
      await tester.pumpAndSettle();
      // Summary cards are the filter; panel holds only 4 sort chips.
      expect(find.byType(AppChoiceChip), findsNWidgets(4));
      expect(find.byType(FilterPill), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('customer_summary_Debtors')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FilterPill), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('relative expiry subtitle replaces status dots/chips', (tester) async {
      // Demo data sells subscriptions, so list rows carry a status dot.
      expect(repo.subscriptions, isNotEmpty);

      await tester.pumpWidget(wrap(const CustomersPage()));
      await tester.pumpAndSettle();

      expect(find.byType(StatusDot), findsNothing);
      expect(find.text('Active'), findsNothing);
      expect(
        find.byKey(const ValueKey('customer_subtitle')),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('subscriptions page filters', () {
    testWidgets('summary pills are the only status filter', (tester) async {
      await tester.pumpWidget(wrap(const SubscriptionsPage()));
      await tester.pumpAndSettle();

      // One system: the summary pills filter, no duplicate chips and
      // no active-filter pill repeating the same choice.
      expect(find.byKey(const ValueKey('sub_summary_Expired')), findsOneWidget);
      expect(find.byType(FilterPill), findsNothing);
      expect(find.byType(AppChoiceChip), findsNothing);

      await tester.tap(find.byKey(const ValueKey('sub_summary_Expired')));
      await tester.pumpAndSettle();
      expect(find.byType(FilterPill), findsNothing);
      // Expired wording is unified and expired cards carry no full
      // red progress bar.
      expect(find.textContaining('days since expiry'), findsWidgets);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      // The panel holds only sort (+ history): 3 sort chips + history chip, labelled.
      await tester.tap(find.byType(FilterToggleButton));
      await tester.pumpAndSettle();
      expect(find.text('Sort by'), findsOneWidget);
      expect(find.byType(AppChoiceChip), findsNWidgets(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('sale form is Persian-clean and save starts disabled', (
      tester,
    ) async {
      AppLocalization.languageCode = 'fa';
      await tester.pumpWidget(
        ChangeNotifierProvider<AppRepository>.value(
          value: repo,
          child: MaterialApp(
            locale: const Locale('fa'),
            supportedLocales: const [Locale('fa')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: AppTheme.light(),
            builder: (context, c) => Directionality(
              textDirection: TextDirection.rtl,
              child: c ?? const SizedBox(),
            ),
            home: const SellSubscriptionPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // No English leak, no duplicate contact label, required wording.
      // The default service name («اشتراک») is inside More details now.
      expect(find.text('Subscription'), findsNothing);
      expect(find.text('اشتراک'), findsNothing);
      expect(find.text('مخاطب'), findsNothing);
      expect(find.text('انتخاب مشتری'), findsOneWidget);
      // Date-range summary is visible; duration editing is in details.
      expect(find.byKey(const ValueKey('sale_date_summary')), findsOneWidget);
      expect(find.text('جزئیات بیشتر'), findsOneWidget);
      expect(find.textContaining('۱ ماه'), findsNothing);
      // Save is visibly disabled until a customer is chosen.
      final save = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('ثبت فروش'),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      expect(save.onPressed, isNull);
      expect(find.text('ابتدا یک مشتری انتخاب کنید.'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('sale_details_toggle')),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('sale_details_toggle')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sale_details_toggle')));
      await tester.pumpAndSettle();
      // Service name is the first detail field, below the fold: scroll
      // it into the lazy list, then the Persian default name shows.
      await tester.scrollUntilVisible(
        find.text('نام سرویس'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('اشتراک'), findsWidgets);
      await tester.scrollUntilVisible(
        find.textContaining('۱ ماه'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('۱ ماه'), findsOneWidget);
      // Short volume labels with the unit as suffix, never truncated.
      await tester.scrollUntilVisible(
        find.text('حجم کل'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('حجم کل'), findsOneWidget);
      expect(find.text('حجم مصرف‌شده'), findsOneWidget);
      expect(find.text('گیگابایت'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('smart floating action button', () {
    testWidgets('slides away on scroll down and returns on scroll up', (
      tester,
    ) async {
      await tester.pumpWidget(app(const HomeShell()));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(DashboardPage), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);

      Offset fabSlide() =>
          tester.widget<AnimatedSlide>(find.byType(AnimatedSlide)).offset;

      expect(fabSlide(), Offset.zero);

      // Slow scrolling accumulates: two short drags hide it too
      // (per-frame deltas alone never crossed the old threshold).
      await tester.drag(find.byType(ListView).first, const Offset(0, -70));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -70));
      await tester.pumpAndSettle();
      expect(fabSlide().dy, greaterThan(0));

      // Scrolling back up brings it home, then a long scroll down
      // moves the button out of the way again.
      await tester.drag(find.byType(ListView).first, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(fabSlide(), Offset.zero);
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
      await tester.pumpAndSettle();
      expect(
        fabSlide().dy,
        greaterThan(0),
        reason: 'the button should slide down and hide',
      );

      // Scrolling back up brings it home.
      await tester.drag(find.byType(ListView).first, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(fabSlide(), Offset.zero);
      expect(tester.takeException(), isNull);
    });
  });
}
