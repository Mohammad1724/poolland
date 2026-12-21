import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/widgets/category_donut_chart.dart';

void main() {
  group('CategoryDonutData.prepare', () {
    test('top 3 plus Other aggregation with honest shares', () {
      final data = CategoryDonutData.prepare({
        'Home': 398,
        'Loan': 355,
        'Transport': 87,
        'Food': 100,
        'Fun': 60,
      });
      expect(data.total, 1000);
      expect(data.slices.map((s) => s.label), [
        'Home',
        'Loan',
        'Food',
        'Other',
      ]);
      expect(data.slices.last.isOther, isTrue);
      expect(data.slices.last.amount, 147);
      final shareSum = data.slices.fold<double>(0, (sum, s) => sum + s.share);
      expect(shareSum, closeTo(1, 0.000001));
      expect(data.slices.first.share, closeTo(0.398, 0.000001));
      expect(
        data.slices.map((s) => s.color),
        CategoryDonutData.palette.take(4),
      );
      // Palette lives in the design tokens, not the widget file.
      expect(CategoryDonutData.palette, DonutColors.palette);
      // «Other» retains its aggregated categories, largest first,
      // with shares of the overall total for the breakdown sheet.
      expect(data.slices.last.breakdown.map((e) => e.label), [
        'Transport',
        'Fun',
      ]);
      expect(data.slices.last.breakdown.map((e) => e.amount), [87, 60]);
      expect(data.slices.last.breakdown.first.share, closeTo(0.087, 0.000001));
      expect(data.slices.first.breakdown, isEmpty);
    });

    test('exactly four categories: Other holds the single smallest', () {
      final data = CategoryDonutData.prepare({
        'Home': 398,
        'Loan': 355,
        'Food': 160,
        'Transport': 87,
      });
      expect(data.slices.length, 4);
      expect(data.slices.last.isOther, isTrue);
      expect(data.slices.last.breakdown.single.label, 'Transport');
      expect(data.slices.last.breakdown.single.amount, 87);
    });

    test('three or fewer categories get no Other slice', () {
      final data = CategoryDonutData.prepare({'A': 30, 'B': 20, 'C': 10});
      expect(data.slices.length, 3);
      expect(data.slices.any((s) => s.isOther), isFalse);
    });

    test('single category is a full ring', () {
      final data = CategoryDonutData.prepare({'Only': 42});
      expect(data.slices.length, 1);
      expect(data.slices.single.share, 1);
    });

    test('empty and non-positive amounts stay empty', () {
      expect(CategoryDonutData.prepare(const {}).isEmpty, isTrue);
      expect(
        CategoryDonutData.prepare({'A': 0, 'B': -5}).isEmpty,
        isTrue,
      );
    });
  });

  group('CategoryDonutChart widget', () {
    setUp(() {
      Motion.motionEnabled = false;
      AppLocalization.languageCode = 'en';
      Fmt.persianDigits = false;
    });
    tearDown(() => Motion.motionEnabled = true);

    Widget wrap(Widget child) => MaterialApp(
      home: Scaffold(
        body: Padding(padding: const EdgeInsets.all(12), child: child),
      ),
    );

    String centerAmount(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('donut_center_amount')))
        .data!;

    testWidgets('no pill by default; tap shows amount only for 3 seconds',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Transport': 87, 'Food': 160},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Default: total in the centre, no percent pill on the chart and
      // no percent in the centre (legend percents remain).
      expect(find.text('Expenses'), findsOneWidget);
      expect(find.text('Incomes'), findsOneWidget);
      expect(find.text('Total expenses'), findsOneWidget);
      expect(find.byKey(const ValueKey('donut_percent_pill')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.byKey(const ValueKey('donut_legend_3')), findsOneWidget);

      // Tapping a legend row shows ONLY the amount in the centre:
      // name and percent already sit in the legend, so they are not
      // repeated inside the circle (name appears once, in legend).
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump();
      expect(find.text('Total expenses'), findsNothing);
      expect(find.text('Loan'), findsOneWidget);
      expect(centerAmount(tester), '355');
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_dot')), findsNothing);
      // Accessibility still announces category, amount and percent.
      expect(find.bySemanticsLabel(RegExp(r'Loan: 355')), findsOneWidget);

      // Still there just before three seconds, gone at three seconds.
      await tester.pump(const Duration(milliseconds: 2999));
      expect(centerAmount(tester), '355');
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('Total expenses'), findsOneWidget);
      expect(find.byKey(const ValueKey('donut_center_label')), findsOneWidget);

      // Tapping a donut segment itself also shows its amount only.
      final centre = tester.getCenter(
        find.byKey(const ValueKey('category_donut')),
      );
      await tester.tapAt(centre + const Offset(45, -45));
      await tester.pump();
      expect(find.text('Home'), findsOneWidget);
      expect(centerAmount(tester), '398');
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      // Same segment again dismisses immediately, timer cancelled.
      await tester.tapAt(centre + const Offset(45, -45));
      await tester.pump();
      expect(find.text('Total expenses'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Total expenses'), findsOneWidget);
    });

    testWidgets('tapping another category resets the 3 second timer',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Transport': 87, 'Food': 160},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Loan'), findsOneWidget);
      expect(centerAmount(tester), '355');
      await tester.tap(find.byKey(const ValueKey('donut_legend_2')));
      await tester.pump(const Duration(seconds: 2));
      // Four seconds after the first tap, two after the second: the
      // second category's amount is still showing. Legend order is
      // Home, Loan, Food, Other (Transport aggregated into Other).
      expect(find.text('Food'), findsOneWidget);
      expect(centerAmount(tester), '160');
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Total expenses'), findsOneWidget);
    });

    testWidgets('toggle cancels the selection timer', (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Transport': 87, 'Food': 160},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump(const Duration(seconds: 1));
      expect(centerAmount(tester), '355');
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(find.byKey(const ValueKey('donut_center_label')), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
      // No lingering timer fires later or stays pending.
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Total incomes'), findsOneWidget);
    });

    testWidgets('fits a narrow width at larger text without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                textScaler: TextScaler.linear(1.25),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {
                    'Home expenses': 398,
                    'Bank loan': 355,
                    'Transport': 87,
                    'Food': 160,
                  },
                  incomeData: {'Salary': 400},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('category_donut')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Persian centre amount fits, percent is Persian',
        (tester) async {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      addTearDown(() {
        AppLocalization.languageCode = 'en';
        Fmt.persianDigits = false;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {
                    'خرجی منزل': 24310000,
                    'وام بانکی': 21710000,
                    'حمل‌ونقل و سوخت': 5320000,
                    'اینترنت و ابزارهای آنلاین': 9780000,
                  },
                  incomeData: {'حقوق': 40000000},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // Centre: one-decimal number + unit line, never an ellipsis.
      final centre = find.byKey(const ValueKey('donut_center_amount'));
      expect(centre, findsOneWidget);
      final centreText = tester.widget<Text>(centre);
      expect(centreText.data, '۶۱·۱');
      expect(centreText.data, isNot(contains('...')));
      expect(centreText.overflow, isNot(TextOverflow.ellipsis));
      // Decimal reads left-to-right: «۶۱·۱», never reversed «۱۰۶۱».
      expect(centreText.textDirection, TextDirection.ltr);
      expect(find.byKey(const ValueKey('donut_percent_pill')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.text('میلیون'), findsOneWidget);
      expect(find.text('مجموع هزینه‌ها'), findsOneWidget);
      // Persian percent: centred-dot decimal + ٪, no Latin % or slash.
      expect(find.textContaining('٪'), findsWidgets);
      expect(find.textContaining('%'), findsNothing);
      expect(Fmt.percent(0.398), contains('۳۹·۸٪'));
      // Legend rows are single-line and equal height; percent chips
      // pin to the far-left edge in one aligned column, and each
      // share bar's fill is the slice's honest fraction of the
      // total. Long names auto-shrink (smaller cap now) to fit in
      // full instead of ellipsizing half the text away.
      final legendName = tester.widget<Text>(
        find.text('اینترنت و ابزارهای آنلاین'),
      );
      expect(legendName.maxLines, 1);
      expect(legendName.softWrap, isFalse);
      expect(legendName.style!.fontSize, greaterThanOrEqualTo(10.5));
      expect(legendName.style!.fontSize, lessThanOrEqualTo(12.5));
      final rowRects = [
        for (var i = 0; i < 4; i++)
          tester.getRect(find.byKey(ValueKey('donut_legend_surface_$i'))),
      ];
      for (final row in rowRects) {
        expect(row.height, closeTo(48, 0.01));
      }
      final chipRects = [
        for (var i = 0; i < 4; i++)
          tester.getRect(
            find.byKey(ValueKey('donut_legend_percent_chip_$i')),
          ),
      ];
      for (var i = 0; i < 4; i++) {
        // Chip hugs the row's left edge (only the 4dp row padding
        // plus border) and chips align down the column.
        expect(chipRects[i].left, closeTo(rowRects[i].left + 5.5, 1));
        expect(chipRects[i].left, closeTo(chipRects.first.left, 0.5));
        expect(chipRects[i].right, closeTo(chipRects.first.right, 0.5));
        expect(chipRects[i].center.dy, closeTo(rowRects[i].center.dy, 1));
      }
      // Share bars: fill width / track width = slice share.
      const total = 24310000 + 21710000 + 5320000 + 9780000;
      const expectedShares = [
        24310000 / total,
        21710000 / total,
        9780000 / total,
        5320000 / total,
      ];
      for (var i = 0; i < 4; i++) {
        final track = tester.getRect(
          find.byKey(ValueKey('donut_legend_share_track_$i')),
        );
        final fill = tester.getRect(
          find.byKey(ValueKey('donut_legend_share_fill_$i')),
        );
        expect(fill.width / track.width, closeTo(expectedShares[i], 0.02));
        expect(fill.height, closeTo(3, 0.01));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('selection is visually tied to its slice and legend row',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Transport': 87, 'Food': 160},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      CategoryDonutPainter painter() =>
          tester
                  .widget<CustomPaint>(find.byKey(const ValueKey('donut_painter')))
                  .painter!
              as CategoryDonutPainter;
      expect(painter().selectedIndex, isNull);
      expect(painter().selectionEmphasis, 0);
      expect(find.byKey(const ValueKey('donut_center_dot')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump();

      // Ring: slice 1 emphasised (raised/thickened, others dimmed).
      expect(painter().selectedIndex, 1);
      expect(painter().selectionEmphasis, 1);
      // Centre: amount only — no name/percent/dot repeated inside;
      // the amount is larger and in a readable slice colour.
      expect(find.byKey(const ValueKey('donut_center_dot')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.text('Loan'), findsOneWidget);
      final amount = tester.widget<Text>(
        find.byKey(const ValueKey('donut_center_amount')),
      );
      expect(amount.data, '355');
      expect(amount.style!.fontSize, FontSizes.display);
      expect(amount.style!.fontWeight, FontWeight.w700);
      expect(
        HSLColor.fromColor(amount.style!.color!).lightness,
        lessThanOrEqualTo(0.37),
      );
      // Legend: selected row bordered/tinted/bold, others dimmed.
      final surface = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('donut_legend_surface_1')),
      );
      final decoration = surface.decoration! as BoxDecoration;
      expect(decoration.border!.top.width, 1.5);
      expect(decoration.border!.top.color, isNot(Colors.transparent));
      expect(decoration.color, isNot(Colors.transparent));
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('donut_legend_name_1')))
            .style!
            .fontWeight,
        FontWeight.w700,
      );
      final dimmed = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const ValueKey('donut_legend_surface_0')),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(dimmed.opacity, 0.5);

      // After three seconds everything returns to normal.
      await tester.pump(const Duration(seconds: 3));
      expect(painter().selectedIndex, isNull);
      expect(painter().selectionEmphasis, 0);
      expect(find.byKey(const ValueKey('donut_center_dot')), findsNothing);
      expect(find.text('Total expenses'), findsOneWidget);
      final restored = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const ValueKey('donut_legend_surface_0')),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(restored.opacity, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('selected amount only fits the hole, dark readable',
        (tester) async {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      addTearDown(() {
        AppLocalization.languageCode = 'en';
        Fmt.persianDigits = false;
      });
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                textScaler: TextScaler.linear(1.25),
              ),
              child: Directionality(
                textDirection: TextDirection.rtl,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: const CategoryDonutChart(
                    expenseData: {
                      'خرجی منزل': 24310000,
                      'وام بانکی': 21710000,
                      'حمل‌ونقل و سوخت': 5320000,
                    },
                    incomeData: {'حقوق': 40000000},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_legend_2')));
      await tester.pump();

      // Long name stays only in the legend; centre is amount + unit.
      expect(find.text('حمل‌ونقل و سوخت'), findsOneWidget);
      expect(find.byKey(const ValueKey('donut_center_label')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.byKey(const ValueKey('donut_center_dot')), findsNothing);
      final amountFinder = find.byKey(const ValueKey('donut_center_amount'));
      final amount = tester.widget<Text>(amountFinder);
      expect(amount.data, '۵·۳');
      expect(find.text('میلیون'), findsOneWidget);
      // Amount stays within the centre column, which itself is inside
      // the donut hole: it cannot run under the slices. Measure the
      // rendered rect, not the Text's layout size: the FittedBox
      // scaleDown shrinks the glyphs to the bounded centre width, and
      // getSize would report the pre-scale layout width instead.
      final centreRect = tester.getRect(
        find.byKey(const ValueKey('donut_center')),
      );
      expect(centreRect.width, lessThanOrEqualTo(70));
      final amountRect = tester.getRect(amountFinder);
      expect(amountRect.width, lessThanOrEqualTo(centreRect.width + 0.5));
      expect(amountRect.left, greaterThanOrEqualTo(centreRect.left - 0.5));
      expect(amountRect.right, lessThanOrEqualTo(centreRect.right + 0.5));
      // Dark theme: centre amount lightened enough to read.
      expect(
        HSLColor.fromColor(amount.style!.color!).lightness,
        greaterThanOrEqualTo(0.69),
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('مجموع هزینه‌ها'), findsOneWidget);
    });

    testWidgets('tapping Other opens its breakdown sheet', (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {
              'Home': 398,
              'Loan': 355,
              'Food': 160,
              'Transport': 87,
              'Fun': 60,
              'Gifts': 40,
            },
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Select a normal category first: opening the sheet must clear
      // that selection so no 3-second timer runs behind the sheet.
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump(const Duration(seconds: 1));
      expect(centerAmount(tester), '355');

      await tester.tap(find.byKey(const ValueKey('donut_legend_3')));
      await tester.pump(const Duration(milliseconds: 300));

      // Sheet: title, total at the top, aggregated categories
      // largest first with amount and percent of the overall total
      // (1100): Transport 87 = 7.9%, Fun 60 = 5.5%, Gifts 40 = 3.6%.
      final sheet = find.byKey(const ValueKey('donut_other_sheet'));
      expect(sheet, findsOneWidget);
      Finder inSheet(String text) =>
          find.descendant(of: sheet, matching: find.text(text));
      expect(inSheet('Other expenses'), findsOneWidget);
      expect(inSheet('187 Toman'), findsOneWidget);
      expect(inSheet('Transport'), findsOneWidget);
      expect(inSheet('87 Toman'), findsOneWidget);
      expect(inSheet('7.9%'), findsOneWidget);
      expect(inSheet('Fun'), findsOneWidget);
      expect(inSheet('60 Toman'), findsOneWidget);
      expect(inSheet('5.5%'), findsOneWidget);
      expect(inSheet('Gifts'), findsOneWidget);
      expect(inSheet('40 Toman'), findsOneWidget);
      expect(inSheet('3.6%'), findsOneWidget);
      // Row keys carry the same sorted order as the visible rows.
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('donut_other_name_0')),
        ).data,
        'Transport',
      );
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('donut_other_percent_0')),
        ).data,
        '7.9%',
      );
      // 'Food' is a top-3 legend row, not part of the sheet.
      expect(inSheet('Food'), findsNothing);
      expect(find.text('Food'), findsOneWidget);
      final rowTops = [
        for (var i = 0; i < 3; i++)
          tester.getTopLeft(find.byKey(ValueKey('donut_other_row_$i'))).dy,
      ];
      expect(rowTops, orderedEquals([...rowTops]..sort()));
      // Centre is back to the total behind the sheet.
      expect(find.text('Total expenses'), findsOneWidget);

      // The sheet stays until dismissed; no timer closes it.
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('donut_other_sheet')), findsOneWidget);

      // Tap outside dismisses. The extra pump lets the dialog route
      // leave the tree after its exit transition completes.
      await tester.tapAt(const Offset(20, 20));
      // First pump starts the exit ticker's frame; the second runs
      // the 220ms transition; the third removes the route.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byKey(const ValueKey('donut_other_sheet')), findsNothing);
      expect(find.text('Transport'), findsNothing);
      // The legend behind the sheet is untouched.
      expect(find.text('Food'), findsOneWidget);
      expect(find.text('Total expenses'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Other sheet title follows the incomes toggle',
        (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398},
            incomeData: {
              'Salary': 500,
              'Sales': 300,
              'Rent': 200,
              'Interest': 60,
              'Gifts': 40,
            },
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_legend_3')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Other incomes'), findsOneWidget);
      expect(find.text('100 Toman'), findsOneWidget);
      expect(find.text('Interest'), findsOneWidget);
      expect(find.text('5.5%'), findsOneWidget);
      expect(find.text('Gifts'), findsOneWidget);
      expect(find.text('3.6%'), findsOneWidget);

      // Back dismisses the sheet, not the page.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      await navigator.maybePop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byKey(const ValueKey('donut_other_sheet')), findsNothing);
      expect(find.text('Total incomes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Other sheet is Persian RTL with Persian percents',
        (tester) async {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      addTearDown(() {
        AppLocalization.languageCode = 'en';
        Fmt.persianDigits = false;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {
                    'خرجی منزل': 39800000,
                    'وام بانکی': 35500000,
                    'خوراکی': 16000000,
                    'درمان': 5300000,
                    'پوشاک': 4200000,
                  },
                  incomeData: {'حقوق': 40000000},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const ValueKey('donut_legend_3')));
      await tester.pump(const Duration(milliseconds: 300));
      final sheet = find.byKey(const ValueKey('donut_other_sheet'));
      expect(sheet, findsOneWidget);
      Finder inSheet(String text) =>
          find.descendant(of: sheet, matching: find.text(text));
      expect(inSheet('سایر هزینه‌ها'), findsOneWidget);
      // The user's own Persian category names, as-is, largest first.
      expect(inSheet('درمان'), findsOneWidget);
      expect(inSheet('پوشاک'), findsOneWidget);
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('donut_other_name_0')),
        ).data,
        'درمان',
      );
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('donut_other_name_1')),
        ).data,
        'پوشاک',
      );
      // خوراکی is a top-3 legend row, not part of the sheet; no
      // English default name leaks into the Persian UI.
      expect(inSheet('خوراکی'), findsNothing);
      expect(find.text('خوراکی'), findsOneWidget);
      expect(find.text('Food'), findsNothing);
      // Percent of the overall total (100.8M): 5.3M = ۵·۳٪, Persian
      // digits with the centred-dot decimal, no Latin %.
      // (Bidi isolates wrap the percent, so match by containment.)
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('donut_other_percent_0')),
        ).data,
        contains('۵·۳٪'),
      );
      expect(
        find.descendant(of: sheet, matching: find.textContaining('%')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.tapAt(const Offset(20, 20));
      // First pump starts the exit ticker's frame; the second runs
      // the 220ms transition; the third removes the route.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.byKey(const ValueKey('donut_other_sheet')), findsNothing);
      expect(find.text('درمان'), findsNothing);
    });

    testWidgets('expense glow is red, income glow is green', (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355},
            incomeData: {'Salary': 400, 'Sales': 100},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      BoxDecoration glow() =>
          tester
                  .widget<AnimatedContainer>(
                    find.byKey(const ValueKey('donut_glow_panel')),
                  )
                  .decoration!
              as BoxDecoration;
      double glowHue() => HSLColor.fromColor(glow().border!.top.color).hue;
      BoxDecoration toggleSurface(String kind) =>
          tester
                  .widget<AnimatedContainer>(
                    find.byKey(ValueKey('donut_toggle_surface_$kind')),
                  )
                  .decoration!
              as BoxDecoration;

      // Expenses: red/rose glow + tinted selected segment. The
      // fill stays faint (border/shadow carry the glow) so the
      // panel never reads as a solid red/green block.
      expect(glowHue(), greaterThan(320));
      expect(glow().color!.a, lessThanOrEqualTo(0.06));
      expect(glow().border!.top.color.a, greaterThanOrEqualTo(0.4));
      expect(glow().boxShadow, isNotEmpty);
      expect(
        HSLColor.fromColor(toggleSurface('expenses').border!.top.color).hue,
        greaterThan(320),
      );
      expect(toggleSurface('incomes').border!.top.color, Colors.transparent);

      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));

      // Incomes: the same panel and segment turn green.
      expect(glowHue(), inInclusiveRange(100, 180));
      expect(glow().color!.a, lessThanOrEqualTo(0.06));
      expect(
        HSLColor.fromColor(toggleSurface('incomes').border!.top.color).hue,
        inInclusiveRange(100, 180),
      );
      expect(toggleSurface('expenses').border!.top.color, Colors.transparent);
      expect(tester.takeException(), isNull);
    });

    testWidgets('card swipe switches expenses/incomes, taps still work',
        (tester) async {
      // RTL like the phone: swipe pulls the content with the finger,
      // so swiping right on the card lands on incomes.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {'Home': 398, 'Loan': 355},
                  incomeData: {'Salary': 400, 'Sales': 100},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total expenses'), findsOneWidget);

      double glowHue() {
        final panel = tester.widget<AnimatedContainer>(
          find.byKey(const ValueKey('donut_glow_panel')),
        );
        final decoration = panel.decoration! as BoxDecoration;
        return HSLColor.fromColor(decoration.border!.top.color).hue;
      }

      // A short, slow drag is not a swipe: kind stays expenses.
      await tester.timedDrag(
        find.byKey(const ValueKey('donut_legend_0')),
        const Offset(-12, 0),
        const Duration(seconds: 1),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // Still expenses (red glow); the centre label may be replaced
      // by a tapped category amount, so assert on the glow instead.
      expect(glowHue(), greaterThan(320));
      expect(find.text('Total incomes'), findsNothing);

      // Deliberate swipe right starting on a legend row: incomes,
      // green glow, and the legend tap does not also fire.
      await tester.timedDrag(
        find.byKey(const ValueKey('donut_legend_0')),
        const Offset(90, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(glowHue(), inInclusiveRange(100, 180));
      expect(centerAmount(tester), '500');

      // Swipe left returns to expenses with the red glow.
      await tester.timedDrag(
        find.byKey(const ValueKey('donut_glow_panel')),
        const Offset(-90, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total expenses'), findsOneWidget);
      expect(glowHue(), greaterThan(320));

      // Swiping further left at the expenses end is a no-op.
      await tester.timedDrag(
        find.byKey(const ValueKey('donut_glow_panel')),
        const Offset(-90, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total expenses'), findsOneWidget);

      // Legend tap still selects (amount only in the centre), and
      // the toggle buttons still switch kind.
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump();
      expect(centerAmount(tester), '355');
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('kind switch animates row, centre and slices', (tester) async {
      Motion.motionEnabled = true;
      addTearDown(() => Motion.motionEnabled = false);
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Food': 100},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 800));
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      // First frame mounts the incoming row and starts the
      // transition post-frame; the next lands mid-animation.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 60));
      // Mid-transition: row is fading/sliding, not swapped instantly.
      final transition = tester.widget<Opacity>(
        find.byKey(const ValueKey('donut_kind_transition')),
      );
      expect(transition.opacity, lessThan(1));
      expect(transition.opacity, greaterThan(0.25));
      final transform = tester.widget<Transform>(
        find.descendant(
          of: find.byKey(const ValueKey('donut_kind_transition')),
          matching: find.byType(Transform),
        ),
      );
      expect(transform.transform.getTranslation().x, isNot(0));
      // Bounded pumps past every duration (page 320ms, quick
      // 200ms, ink ripple) so nothing is left running or pending.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.hasRunningAnimations, isFalse);
      final settled = tester.widget<Opacity>(
        find.byKey(const ValueKey('donut_kind_transition')),
      );
      expect(settled.opacity, closeTo(1, 0.001));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(centerAmount(tester), '400');
      expect(tester.takeException(), isNull);
    });

    testWidgets('single category: compact, no ring emphasis, Persian 100%',
        (tester) async {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      addTearDown(() {
        AppLocalization.languageCode = 'en';
        Fmt.persianDigits = false;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {
                    'خرجی منزل': 24300000,
                    'وام بانکی': 21700000,
                    'حمل‌ونقل و سوخت': 5500000,
                    'خوراکی': 10000000,
                  },
                  incomeData: {'حقوق': 39900000},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // Four expense slices keep the full approved box.
      expect(
        tester.getSize(find.byKey(const ValueKey('category_donut'))).height,
        128,
      );

      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      // One income category compacts the chart area instead of
      // leaving a mostly-empty card.
      expect(
        tester.getSize(find.byKey(const ValueKey('category_donut'))).height,
        108,
      );
      // Percent is Persian «۱۰۰٪», never Latin 100%.
      expect(find.textContaining('۱۰۰٪'), findsOneWidget);
      expect(find.textContaining('100%'), findsNothing);
      expect(Fmt.percent(1, persian: true), '\u2066۱۰۰٪\u2069');

      await tester.tap(find.byKey(const ValueKey('donut_legend_0')));
      await tester.pump();
      // Ring unchanged (no pop/thicken emphasis with nothing to dim),
      // but the legend row highlights and the centre shows the amount.
      final painter =
          tester
                  .widget<CustomPaint>(
                    find.byKey(const ValueKey('donut_painter')),
                  )
                  .painter!
              as CategoryDonutPainter;
      expect(painter.selectionEmphasis, 0);
      expect(painter.selectedIndex, isNull);
      final surface = tester.widget<AnimatedContainer>(
        find.byKey(const ValueKey('donut_legend_surface_0')),
      );
      expect(
        (surface.decoration! as BoxDecoration).border!.top.color,
        isNot(Colors.transparent),
      );
      expect(centerAmount(tester), '۳۹·۹');
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('مجموع درآمدها'), findsOneWidget);
    });


    testWidgets('long Persian legend names show in full on a phone',
        (tester) async {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = true;
      addTearDown(() {
        AppLocalization.languageCode = 'en';
        Fmt.persianDigits = false;
      });
      // Real Vazirmatn metrics: the test font is far wider than the
      // phone font and would ellipsize names that fit on device.
      await tester.runAsync(() async {
        final loader = FontLoader('Vazirmatn')
          ..addFont(
            rootBundle.load('assets/fonts/Vazirmatn-Regular.ttf'),
          )
          ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Medium.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Vazirmatn-Bold.ttf'));
        await loader.load();
      });
      tester.view.physicalSize = const Size(412, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'Vazirmatn'),
          home: Scaffold(
            body: Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: const CategoryDonutChart(
                  expenseData: {
                    'خرید سرور / VPS': 4900000,
                    'اینترنت و ابزارهای کاری': 1000000,
                  },
                  incomeData: {
                    'فروش اشتراک': 12500000,
                    'تمدید اشتراک': 2500000,
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // Two categories: donut stepped down to 120 for legend width.
      expect(
        tester.getSize(find.byKey(const ValueKey('category_donut'))).height,
        120,
      );
      for (final name in ['خرید سرور / VPS', 'اینترنت و ابزارهای کاری']) {
        // Full name present, no ellipsis, auto-shrunk within bounds,
        // and its rendered rect stays inside its legend row.
        expect(find.text(name), findsOneWidget, reason: name);
        final text = tester.widget<Text>(find.text(name));
        expect(text.overflow, TextOverflow.visible, reason: name);
        expect(text.style!.fontSize, greaterThanOrEqualTo(10.5), reason: name);
        expect(text.style!.fontSize, lessThanOrEqualTo(12.5), reason: name);
      }
      for (var i = 0; i < 2; i++) {
        final row = tester.getRect(
          find.byKey(ValueKey('donut_legend_surface_$i')),
        );
        final nameRect = tester.getRect(
          find.byKey(ValueKey('donut_legend_name_$i')),
        );
        expect(row.height, closeTo(48, 0.01));
        expect(nameRect.left, greaterThanOrEqualTo(row.left - 0.5));
        expect(nameRect.right, lessThanOrEqualTo(row.right + 0.5));
      }
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('فروش اشتراک'), findsOneWidget);
      expect(find.text('تمدید اشتراک'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('dashboard arrange button is called Customize', () {
      AppLocalization.languageCode = 'fa';
      addTearDown(() => AppLocalization.languageCode = 'en');
      expect('Customize'.tr, 'شخصی‌سازی');
      expect('Customize dashboard'.tr, 'شخصی‌سازی داشبورد');
      AppLocalization.languageCode = 'en';
      expect('Customize'.tr, 'Customize');
    });

    testWidgets('empty state keeps the toggle working', (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {},
            incomeData: {'Salary': 10},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('No transactions this month'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
    });
  });
}
