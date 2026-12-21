import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/forms/sms_review_sheet.dart';
import 'package:poolland/ui/lock/pin_pad.dart';
import 'package:poolland/ui/motion_kit.dart';
import 'package:poolland/ui/reports_page.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/common_charts.dart';
import 'package:poolland/ui/widgets/date_picker.dart';
import 'package:poolland/ui/widgets/ledger_nav_bar.dart';
import 'package:poolland/ui/widgets/widgets.dart';
import 'package:provider/provider.dart';

/// Stage 5: Persian digits (calendar, chart axis, counters), swipe-row
/// custom actions, segment selected semantics, chart text summaries,
/// reduced-motion gaps, staggered list entry, refreshable empty lists and
/// the Reports empty state.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    Motion.motionEnabled = false;
    Fmt.persianDigits = false;
    AppLocalization.languageCode = 'fa';
  });

  Widget wrap(
    Widget child, {
    bool disableAnimations = false,
    String language = 'en',
  }) {
    AppLocalization.languageCode = language;
    return MaterialApp(
      locale: Locale(language),
      supportedLocales: const [Locale('en'), Locale('fa')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light(),
      builder: (context, c) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: Directionality(
          textDirection: language == 'fa'
              ? TextDirection.rtl
              : TextDirection.ltr,
          child: c ?? const SizedBox(),
        ),
      ),
      home: Scaffold(body: child),
    );
  }

  group('Persian digits', () {
    test('numeric trArgs follow the Persian-digits preference', () {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      expect(
        '{count} transactions awaiting review'.trArgs({'count': 12}),
        contains('۱۲'),
      );
      expect(
        '{count} transactions awaiting review'.trArgs({'count': 1500}),
        contains('۱٬۵۰۰'),
      );
      // Persian UI keeps Persian digits even if an old install stored
      // the toggle off.
      Fmt.persianDigits = false;
      expect(
        '{count} transactions awaiting review'.trArgs({'count': 12}),
        contains('۱۲'),
      );
      // String arguments (formatted amounts, user data) pass through.
      Fmt.persianDigits = true;
      expect('Card {card}'.trArgs({'card': '6037'}), contains('6037'));
    });

    test('chart axis uses Persian unit words, not Latin suffixes', () {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      expect(Fmt.axisShort(1500000), '\u2067\u2066۱·۵\u2069 میلیون\u2069');
      expect(Fmt.axisShort(340000), contains('هزار'));
      expect(Fmt.axisShort(2500000000), contains('میلیارد'));
      AppLocalization.languageCode = 'en';
      Fmt.persianDigits = false;
      expect(Fmt.axisShort(1500000), '1.5M');
      expect(Fmt.axisShort(340000), '340K');
    });

    testWidgets('calendar shows Persian year, days and weekday initials', (
      tester,
    ) async {
      Fmt.persianDigits = true;
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => FilledButton(
              onPressed: () =>
                  showJalaliPicker(context, initial: DateTime(2026, 10, 3)),
              child: const Text('open'),
            ),
          ),
          language: 'fa',
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      // 2026-10-03 is 11 Mehr 1405.
      expect(find.text('مهر ۱۴۰۵'), findsOneWidget);
      expect(find.text('۱۱'), findsOneWidget);
      expect(find.text('ش'), findsWidgets); // شنبه initial, not 'S'
      expect(find.text('S'), findsNothing);
      // The selected day announces its full date.
      final semantics = tester.getSemantics(find.text('۱۱'));
      expect(semantics.label, contains('مهر'));
      expect(
        semantics.getSemanticsData().flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
    });
  });

  group('swipe row custom actions', () {
    testWidgets('actions ride on the row; closed panel is not focusable', (
      tester,
    ) async {
      var edited = false;
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrap(
          SwipeActions(
            actions: [
              SwipeAction(
                icon: Icons.edit_rounded,
                label: 'Edit',
                color: Colors.blue,
                onTap: () => edited = true,
              ),
              SwipeAction(
                icon: Icons.delete_rounded,
                label: 'Delete',
                color: Colors.red,
                onTap: () {},
              ),
            ],
            child: const ListTile(title: Text('Row')),
          ),
        ),
      );
      await tester.pump();
      final row = tester.getSemantics(find.text('Row'));
      final actions =
          row.getSemanticsData().customSemanticsActionIds ?? const <int>[];
      expect(actions.length, 2);
      // The invisible panel buttons are excluded from the semantics tree:
      // only the custom actions name them.
      expect(find.bySemanticsLabel('Edit'), findsNothing);
      expect(find.bySemanticsLabel('Delete'), findsNothing);
      // Invoking the custom action runs the operation without a swipe.
      row.owner!.performAction(
        row.id,
        ui.SemanticsAction.customAction,
        actions.first,
      );
      await tester.pump();
      expect(edited, isTrue);
      handle.dispose();
    });
  });

  group('segment selected semantics', () {
    testWidgets('scope magnetic bar reports the selected segment', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrap(
          ScopeMagneticBar(personalProgress: 1, onSelectScope: (_) {}),
          language: 'fa',
        ),
      );
      await tester.pump();
      final personal = tester.getSemantics(find.text('شخصی'));
      final business = tester.getSemantics(find.text('کسب‌وکار'));
      expect(
        personal.getSemanticsData().flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
      expect(personal.getSemanticsData().flagsCollection.isButton, isTrue);
      expect(
        business.getSemanticsData().flagsCollection.isSelected,
        isNot(ui.Tristate.isTrue),
      );
      handle.dispose();
    });
  });

  group('chart text summaries', () {
    testWidgets('bar chart announces its totals', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrap(
          SizedBox(
            height: 220,
            child: MonthlyBarChart(
              points: [
                MonthPoint(
                  monthStart: DateTime(2026, 9, 23),
                  income: 1000,
                  expense: 400,
                ),
                MonthPoint(
                  monthStart: DateTime(2026, 10, 23),
                  income: 2000,
                  expense: 600,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.bySemanticsLabel(
          RegExp(r'Total income .*3,000.*total expense .*1,000.*2 periods'),
        ),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('category chart announces total and largest category', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrap(const CategoryPieChart(data: {'Food': 750, 'Rent': 250})),
      );
      await tester.pump();
      expect(
        find.bySemanticsLabel(RegExp(r'Largest category Food with 75')),
        findsOneWidget,
      );
      handle.dispose();
    });
  });

  group('reduced motion', () {
    testWidgets('nav pill lands instantly, no travel or bounce', (
      tester,
    ) async {
      Motion.motionEnabled = true;
      var index = 0;
      await tester.pumpWidget(
        wrap(
          StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                FilledButton(
                  onPressed: () => setState(() => index = 2),
                  child: const Text('go'),
                ),
                LedgerNavBar(
                  index: index,
                  onDestinationSelected: (i) => setState(() => index = i),
                  destinations: const [
                    LedgerNavDestination(
                      icon: Icons.home_outlined,
                      selectedIcon: Icons.home_rounded,
                      label: 'One',
                    ),
                    LedgerNavDestination(
                      icon: Icons.people_outline_rounded,
                      selectedIcon: Icons.people_rounded,
                      label: 'Two',
                    ),
                    LedgerNavDestination(
                      icon: Icons.bar_chart_outlined,
                      selectedIcon: Icons.bar_chart_rounded,
                      label: 'Three',
                    ),
                  ],
                ),
              ],
            ),
          ),
          disableAnimations: true,
        ),
      );
      // Invoke directly: a tap ripple is itself a running animation and
      // would mask the pill's.
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'go'))
          .onPressed!();
      await tester.pump();
      // One frame later the pill is already on the third cell: no pending
      // animation frames at all.
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('aurora, list entry, PIN shake and EmptyState stay still', (
      tester,
    ) async {
      Motion.motionEnabled = true;
      await tester.pumpWidget(
        wrap(
          const Column(
            children: [
              AmbientAurora(height: 80),
              EnterMotion(index: 3, child: Text('item')),
              PinDots(length: 4, filled: 4, error: true),
              Expanded(
                child: EmptyState(icon: Icons.inbox_rounded, title: 'Empty'),
              ),
            ],
          ),
          disableAnimations: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.text('item'), findsOneWidget);
      // No fade wrapper left around the entered item.
      expect(
        find.ancestor(of: find.text('item'), matching: find.byType(Opacity)),
        findsNothing,
      );
    });

    testWidgets('chart bars are at full height immediately', (tester) async {
      Motion.motionEnabled = true;
      await tester.pumpWidget(
        wrap(
          SizedBox(
            height: 220,
            child: MonthlyBarChart(
              points: [
                MonthPoint(
                  monthStart: DateTime(2026, 9, 23),
                  income: 1000,
                  expense: 400,
                ),
              ],
            ),
          ),
          disableAnimations: true,
        ),
      );
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('staggered entry animates first items, not scrolled ones', (
      tester,
    ) async {
      Motion.motionEnabled = true;
      await tester.pumpWidget(
        wrap(
          const Column(
            children: [
              EnterMotion(index: 0, child: Text('first')),
              EnterMotion(index: 20, child: Text('scrolled')),
            ],
          ),
        ),
      );
      await tester.pump();
      // Past the stagger cap: mounted by scrolling, shown at once.
      expect(
        find.ancestor(
          of: find.text('scrolled'),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(find.text('first'), findsOneWidget);
    });
  });

  group('refreshable empty lists and Reports empty state', () {
    testWidgets('EmptyState pull-to-refresh fires', (tester) async {
      var refreshed = false;
      await tester.pumpWidget(
        wrap(
          EmptyState(
            icon: Icons.people_outline_rounded,
            title: 'No customers yet',
            onRefresh: () async => refreshed = true,
          ),
        ),
      );
      await tester.pump();
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, 300),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(refreshed, isTrue);
    });

    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('poolland_stage5');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
    });

    tearDown(() async {
      await store.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    testWidgets('Reports shows an empty state for an empty period', (
      tester,
    ) async {
      AppLocalization.languageCode = 'en';
      await tester.pumpWidget(
        ChangeNotifierProvider<AppRepository>.value(
          value: repo,
          child: wrap(const ReportsPage()),
        ),
      );
      await tester.pump();
      expect(find.text('No data in this period'), findsOneWidget);
      expect(find.byType(RefreshIndicator), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
