import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../design.dart';
import '../motion_kit.dart';

import '../../core/format_utils.dart';
import '../../core/localization.dart';
import '../../core/money.dart';
import '../../data/ledger.dart';

/// Income and expense bar chart for selected time periods
/// (daily, weekly, or monthly).
///
/// Bars grow from the baseline with a small stagger on first appearance and
/// a slow ambient shimmer sweeps across, matching the dashboard chart.
class PeriodBarChart extends StatefulWidget {
  const PeriodBarChart({
    super.key,
    required this.points,
    required this.labelOf,
    this.height = 200,
    this.showIncome = true,
  });

  final List<DayPoint> points;
  final String Function(DayPoint point) labelOf;
  final double height;
  final bool showIncome;

  @override
  State<PeriodBarChart> createState() => _PeriodBarChartState();
}

class _PeriodBarChartState extends State<PeriodBarChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  );

  @override
  void initState() {
    super.initState();
    if (Motion.motionEnabled) {
      _grow.forward();
    } else {
      _grow.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion: bars/sections at full height immediately.
    if (Motion.reduced(context)) {
      _grow.stop();
      _grow.value = 1;
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  /// Per-group growth factor: group [i] starts slightly after the previous
  /// one, so the bars rise like a wave.
  double _f(int i) {
    if (!Motion.motionEnabled) return 1;
    final start = math.min(i * 0.06, 0.42);
    final t = ((_grow.value - start) / (1 - start)).clamp(0.0, 1.0);
    return Curves.easeOutCubic.transform(t);
  }

  @override
  Widget build(BuildContext context) {
    final points = widget.points;
    final labelOf = widget.labelOf;
    final height = widget.height;
    final showIncome = widget.showIncome;
    if (points.isEmpty) return const SizedBox.shrink();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final maxValue = points
        .expand((p) => showIncome ? [p.income, p.expense] : [p.expense])
        .fold<double>(0, (a, b) => a > b ? a : b);
    final maxY = maxValue <= 0 ? 1000.0 : maxValue * 1.25;

    return AnimatedBuilder(
      animation: _grow,
      builder: (context, _) {
        final chart = SizedBox(
          height: height,
          child: BarChart(
            BarChartData(
              maxY: maxY,
              alignment: BarChartAlignment.spaceAround,
              barTouchData: BarTouchData(
                touchTooltipData: BarTouchTooltipData(
                  getTooltipColor: (group) =>
                      Theme.of(context).snackBarTheme.backgroundColor!,
                  getTooltipItem: (group, groupIndex, rod, rodIndex) =>
                      BarTooltipItem(
                        Money.text(rod.toY, compact: true, withSymbol: false),
                        const TextStyle(
                          fontFamily: 'Vazirmatn',
                          color: Colors.white,
                          fontSize: FontSizes.caption,
                        ),
                      ),
                ),
              ),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: AppLocalization.languageCode == 'fa'
                        ? 62
                        : 46,
                    getTitlesWidget: (value, meta) {
                      if (value == 0) return const SizedBox.shrink();
                      return Text(
                        Fmt.axisShort(value),
                        style: TextStyle(
                          fontSize:
                              FontSizes.chartAxis, // documented axis exception,
                          color: onSurface.withValues(alpha: 0.65),
                        ),
                        textAlign: TextAlign.left,
                      );
                    },
                  ),
                ),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 26,
                    getTitlesWidget: (value, meta) {
                      final i = value.toInt();
                      if (i < 0 || i >= points.length) {
                        return const SizedBox.shrink();
                      }
                      // Show every other label to avoid clutter.
                      if (points.length > 16 && i % 2 != 0) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          labelOf(points[i]),
                          style: TextStyle(
                            fontSize: FontSizes
                                .chartAxis, // documented axis exception,
                            color: onSurface.withValues(alpha: 0.7),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
              gridData: FlGridData(
                show: true,
                drawVerticalLine: false,
                getDrawingHorizontalLine: (value) => FlLine(
                  color: onSurface.withValues(alpha: 0.08),
                  strokeWidth: 1,
                ),
              ),
              borderData: FlBorderData(show: false),
              barGroups: [
                for (var i = 0; i < points.length; i++)
                  BarChartGroupData(
                    x: i,
                    barsSpace: showIncome ? 3 : 0,
                    barRods: [
                      if (showIncome)
                        BarChartRodData(
                          toY: points[i].income * _f(i),
                          color: SemanticColors.of(context).revenue,
                          width: showIncome ? 7 : 12,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(4),
                          ),
                        ),
                      BarChartRodData(
                        toY: points[i].expense * _f(i),
                        color: SemanticColors.of(context).expense,
                        width: showIncome ? 7 : 12,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        );
        // The chart is a picture to a screen reader: it carries a spoken
        // summary of its totals, and the axis tick labels stay out of the
        // semantics tree.
        return Semantics(
          image: true,
          label: 'Income and expense chart. Total income {income}, total expense {expense} over {count} periods.'
              .trArgs({
                'income': Money.text(
                  showIncome
                      ? points.fold<double>(0, (a, p) => a + p.income)
                      : 0,
                ),
                'expense': Money.text(
                  points.fold<double>(0, (a, p) => a + p.expense),
                ),
                'count': points.length,
              }),
          child: ExcludeSemantics(
            child: ShimmerSweep(child: RepaintBoundary(child: chart)),
          ),
        );
      },
    );
  }
}
