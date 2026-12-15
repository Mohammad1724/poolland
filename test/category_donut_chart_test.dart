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
