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
      expect(data.largestIndex, 0);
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
      expect(data.largestIndex, 0);
    });

    test('empty and non-positive amounts stay empty', () {
      expect(CategoryDonutData.prepare(const {}).isEmpty, isTrue);
      expect(
        CategoryDonutData.prepare({'A': 0, 'B': -5}).isEmpty,
        isTrue,
      );
      expect(CategoryDonutData.prepare(const {}).largestIndex, isNull);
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

    testWidgets('toggle, legend selection and reset', (tester) async {
      await tester.pumpWidget(
        wrap(
          const CategoryDonutChart(
            expenseData: {'Home': 398, 'Loan': 355, 'Transport': 87, 'Food': 160},
            incomeData: {'Salary': 400},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Expenses by default: centre total + largest percent pill.
      expect(find.text('Expenses'), findsOneWidget);
      expect(find.text('Incomes'), findsOneWidget);
      expect(find.text('Total expenses'), findsOneWidget);
      expect(find.text('39.8%'), findsWidgets);
      expect(find.byKey(const ValueKey('donut_legend_3')), findsOneWidget);

      // Selecting a legend row moves the centre to that category.
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total expenses'), findsNothing);
      expect(find.text('Loan'), findsWidgets);

      // Tapping again resets to the total.
      await tester.tap(find.byKey(const ValueKey('donut_legend_1')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total expenses'), findsOneWidget);

      // Toggle to incomes: single category, full ring.
      await tester.tap(find.byKey(const ValueKey('donut_toggle_incomes')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Total incomes'), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
      expect(find.text('100%'), findsWidgets);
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
