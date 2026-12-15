import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/money_river_chart.dart';

MonthPoint point(int month, double income, double expense) => MonthPoint(
  monthStart: J.toDate(1405, month, 1),
  income: income,
  expense: expense,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MoneyRiverData.prepare', () {
    test('trims leading all-zero months, keeps interior zeros', () {
      final data = MoneyRiverData.prepare([
        point(4, 0, 0),
        point(5, 0, 0),
        point(6, 0, 0),
        point(7, 10, 30),
        point(8, 0, 0),
        point(9, 40, 20),
      ]);
      expect(data.points.length, 3);
      expect(data.points.first.income, 10);
      expect(data.points[1].income, 0);
      expect(data.points[1].expense, 0);
      expect(data.maxValue, 40);
    });

    test('single month with data stays a single point', () {
      final data = MoneyRiverData.prepare([
        point(7, 0, 0),
        point(8, 0, 0),
        point(9, 25, 60),
      ]);
      expect(data.points.length, 1);
      expect(data.gapSegments, isEmpty);
      expect(data.incomeFraction(0), closeTo(25 / 60, 0.0001));
      expect(data.expenseFraction(0), 1);
    });

    test('all zero is empty', () {
      final data = MoneyRiverData.prepare([
        point(7, 0, 0),
        point(8, 0, 0),
        point(9, 0, 0),
      ]);
      expect(data.isEmpty, isTrue);
      expect(data.maxValue, 0);
      expect(data.gapSegments, isEmpty);
    });

    test('gap segments split at surplus/deficit crossing', () {
      final data = MoneyRiverData.prepare([
        point(7, 100, 0), // net +100
        point(8, 0, 100), // net -100, crossing halfway
        point(9, 0, 50), // net -50
      ]);
      expect(data.gapSegments.length, 3);
      expect(data.gapSegments[0].sign, 1);
      expect(data.gapSegments[0].endT, closeTo(0.5, 0.0001));
      expect(data.gapSegments[1].sign, -1);
      expect(data.gapSegments[1].startT, closeTo(0.5, 0.0001));
      expect(data.gapSegments[2].sign, -1);
      expect(data.gapSegments[2].startIndex, 1);
    });

    test('equal income and expense is a zero-sign gap', () {
      final data = MoneyRiverData.prepare([
        point(8, 50, 50),
        point(9, 50, 50),
      ]);
      expect(data.gapSegments.single.sign, 0);
    });
  });

  group('MoneyRiverChart widget', () {
    Widget wrap(Widget child) {
      AppLocalization.languageCode = 'en';
      return MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Padding(padding: const EdgeInsets.all(16), child: child),
        ),
      );
    }

    testWidgets('renders legend, months, selected summary; tap reselects', (
      tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          MoneyRiverChart(
            points: [
              point(4, 0, 0),
              point(5, 0, 0),
              point(6, 0, 0),
              point(7, 2000000, 9000000),
              point(8, 41000000, 55000000),
              point(9, 40000000, 63000000),
            ],
          ),
        ),
      );
      // Bounded pumps only: flow animation is disabled in tests by the
      // suite config (Motion.motionEnabled = false).
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Income'), findsWidgets);
      expect(find.text('Expense'), findsWidgets);
      expect(find.text('Net'), findsOneWidget);
      // Leading zero months (Tir/Mordad/Shahrivar) are trimmed.
      expect(find.text('Tir'), findsNothing);
      expect(find.text('Mehr'), findsOneWidget);
      expect(find.text('Aban'), findsOneWidget);
      expect(find.text('Azar'), findsWidgets);

      // Latest month selected by default; its net is negative.
      expect(find.textContaining('−23'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('money_river_month_0')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('−7'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('all-zero data renders compact empty state', (tester) async {
      await tester.pumpWidget(
        wrap(
          MoneyRiverChart(
            points: [point(7, 0, 0), point(8, 0, 0), point(9, 0, 0)],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('No income or expense yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('single month renders without exception', (tester) async {
      await tester.pumpWidget(
        wrap(MoneyRiverChart(points: [point(9, 40000000, 63000000)])),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Azar'), findsWidgets);
      expect(find.textContaining('−23'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
