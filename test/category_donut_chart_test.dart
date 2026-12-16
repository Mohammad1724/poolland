import 'package:flutter/material.dart';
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

    testWidgets('no pill by default; tap shows details for 3 seconds',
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

      // Tapping a legend row shows name + amount + percent in centre.
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump();
      expect(find.text('Total expenses'), findsNothing);
      expect(find.text('Loan'), findsWidgets);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('donut_center_amount')))
            .data,
        '355',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('donut_center_percent')))
            .data,
        contains('35.5%'),
      );

      // Still there just before three seconds, gone at three seconds.
      await tester.pump(const Duration(milliseconds: 2999));
      expect(find.byKey(const ValueKey('donut_center_percent')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
      expect(find.text('Total expenses'), findsOneWidget);

      // Tapping a donut segment itself also shows its details.
      final centre = tester.getCenter(
        find.byKey(const ValueKey('category_donut')),
      );
      await tester.tapAt(centre + const Offset(45, -45));
      await tester.pump();
      expect(find.text('Home'), findsWidgets);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsOneWidget);
      // Same segment again dismisses immediately, timer cancelled.
      await tester.tapAt(centre + const Offset(45, -45));
      await tester.pump();
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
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
      expect(find.text('Loan'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('donut_legend_2')));
      await tester.pump(const Duration(seconds: 2));
      // Four seconds after the first tap, two after the second: the
      // second category is still showing. Legend order is Home, Loan,
      // Food, Other (Transport is aggregated into Other).
      expect(find.text('Food'), findsWidgets);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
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
      expect(find.byKey(const ValueKey('donut_center_percent')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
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
      // Long legend name wraps instead of truncating.
      final legendName = tester.widget<Text>(
        find.text('اینترنت و ابزارهای آنلاین'),
      );
      expect(legendName.maxLines, 2);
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
      // Centre: dot + bold name/percent in a readable slice colour.
      expect(find.byKey(const ValueKey('donut_center_dot')), findsOneWidget);
      final label = tester.widget<Text>(
        find.byKey(const ValueKey('donut_center_label')),
      );
      expect(label.data, 'Loan');
      expect(label.style!.fontWeight, FontWeight.w900);
      expect(
        HSLColor.fromColor(label.style!.color!).lightness,
        lessThanOrEqualTo(0.37),
      );
      final percent = tester.widget<Text>(
        find.byKey(const ValueKey('donut_center_percent')),
      );
      expect(percent.style!.color, label.style!.color);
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
        FontWeight.w900,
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
      final restored = tester.widget<AnimatedOpacity>(
        find.ancestor(
          of: find.byKey(const ValueKey('donut_legend_surface_0')),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(restored.opacity, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('long selected label wraps inside the hole, dark readable',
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

      final labelFinder = find.byKey(const ValueKey('donut_center_label'));
      final label = tester.widget<Text>(labelFinder);
      expect(label.data, 'حمل‌ونقل و سوخت');
      expect(label.maxLines, 2);
      expect(label.softWrap, isTrue);
      // Label stays within the centre column, which itself is inside
      // the donut hole: it cannot run under the slices.
      final centreWidth = tester
          .getSize(find.byKey(const ValueKey('donut_center')))
          .width;
      expect(centreWidth, lessThanOrEqualTo(70));
      expect(
        tester.getSize(labelFinder).width,
        lessThanOrEqualTo(centreWidth),
      );
      // Dark theme: centre name lightened enough to read.
      expect(
        HSLColor.fromColor(label.style!.color!).lightness,
        greaterThanOrEqualTo(0.69),
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('donut_center_percent')), findsNothing);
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
