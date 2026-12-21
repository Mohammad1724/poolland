import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import '../design.dart';
import '../motion_kit.dart';

import '../../core/format_utils.dart';
import '../../core/localization.dart';
import '../../core/jalali_utils.dart';
import '../../core/money.dart';
import '../../data/ledger.dart';

/// Monthly income and expense bar chart.
///
/// The bars grow from the baseline with a small stagger the first time the
/// chart appears, and a soft shimmer sweeps across it every few seconds
/// (ambient: off in tests and under reduced motion).
class MonthlyBarChart extends StatefulWidget {
  const MonthlyBarChart({super.key, required this.points, this.height = 190});

  final List<MonthPoint> points;
  final double height;

  @override
  State<MonthlyBarChart> createState() => _MonthlyBarChartState();
}

class _MonthlyBarChartState extends State<MonthlyBarChart>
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
    if (points.isEmpty) return const SizedBox.shrink();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final maxValue = points
        .expand((p) => [p.income, p.expense])
        .fold<double>(0, (a, b) => a > b ? a : b);
    final maxY = maxValue <= 0 ? 1000.0 : maxValue * 1.25;

    return AnimatedBuilder(
      animation: _grow,
      builder: (context, _) {
        final chart = BarChart(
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
                  reservedSize: AppLocalization.languageCode == 'fa' ? 66 : 46,
                  interval: maxY / 4,
                  getTitlesWidget: (value, meta) {
                    if (value == 0) return const SizedBox.shrink();
                    return Text(
                      Fmt.axisShort(value),
                      style: TextStyle(
                        fontSize:
                            FontSizes.caption,
                        color: SemanticColors.of(context).muted,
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
                    final j = J.of(points[i].monthStart);
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        Fmt.monthName(j.month),
                        style: TextStyle(
                          fontSize:
                              FontSizes.caption,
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
                  barsSpace: 4,
                  barRods: [
                    BarChartRodData(
                      toY: points[i].income * _f(i),
                      color: SemanticColors.of(context).revenue,
                      width: 11,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(4),
                      ),
                    ),
                    BarChartRodData(
                      toY: points[i].expense * _f(i),
                      color: SemanticColors.of(context).expense,
                      width: 11,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(4),
                      ),
                    ),
                  ],
                ),
            ],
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
                  points.fold<double>(0, (a, p) => a + p.income),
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

/// Pie chart showing category shares
/// Category shares as a donut. Sections open up from zero the first time
/// the chart appears.
class CategoryPieChart extends StatefulWidget {
  const CategoryPieChart({super.key, required this.data, this.size = 170});

  final Map<String, double> data;
  final double size;

  @override
  State<CategoryPieChart> createState() => _CategoryPieChartState();
}

class _CategoryPieChartState extends State<CategoryPieChart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 750),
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

  // One category palette app-wide: the approved donut colours.
  List<Color> get _palette => DonutColors.palette;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final size = widget.size;
    final entries = data.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (entries.isEmpty) return const SizedBox.shrink();
    final total = entries.fold<double>(0, (a, b) => a + b.value);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return AnimatedBuilder(
      animation: _grow,
      builder: (context, _) {
        final t = Motion.motionEnabled
            ? Curves.easeOutCubic.transform(_grow.value)
            : 1.0;
        final sectionRadius = size * 0.26 * (0.55 + 0.45 * t);
        final chart = Row(
          children: [
            // Spoken summary for the ring; the legend beside it stays
            // readable text for screen readers.
            Semantics(
              image: true,
              label: 'Category chart. Total {total}. Largest category {category} with {share}.'
                  .trArgs({
                    'total': Money.text(total),
                    'category': entries.first.key.tr,
                    'share': Fmt.percent(entries.first.value / total),
                  }),
              child: ExcludeSemantics(
                child: SizedBox(
                  height: size,
                  width: size,
                  child: PieChart(
                    PieChartData(
                      startDegreeOffset: -90,
                      sectionsSpace: 2,
                      centerSpaceRadius: size * 0.21,
                      sections: [
                        for (var i = 0; i < entries.length; i++)
                          PieChartSectionData(
                            value: entries[i].value * (t == 0 ? 0.0001 : t),
                            color: _palette[i % _palette.length],
                            radius: sectionRadius,
                            showTitle: false,
                            badgePositionPercentageOffset: 0.5,
                            badgeWidget: entries[i].value / total >= 0.10
                                ? SizedBox(
                                    width: (sectionRadius - 6).clamp(
                                      16.0,
                                      size,
                                    ),
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: Text(
                                        Fmt.percent(entries[i].value / total),
                                        textDirection: TextDirection.ltr,
                                        style: TextStyle(
                                          fontFamily: 'Vazirmatn',
                                          fontSize: FontSizes.caption,
                                          fontWeight: FontWeight.w700,
                                          // Ink chosen per slice: white
                                          // fails on the orange/green
                                          // donut colours.
                                          color:
                                              ThemeData.estimateBrightnessForColor(
                                                    _palette[i %
                                                        _palette.length],
                                                  ) ==
                                                  Brightness.dark
                                              ? Colors.white
                                              : SemanticColors.of(
                                                  context,
                                                ).background,
                                          height: 1.0,
                                        ),
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < entries.length && i < 6; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Container(
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              color: _palette[i % _palette.length],
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              entries[i].key.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: FontSizes.caption,
                              ),
                            ),
                          ),
                          Text(
                            Money.text(
                              entries[i].value,
                              compact: true,
                              withSymbol: false,
                            ),
                            style: TextStyle(
                              fontSize: FontSizes.caption,
                              fontWeight: FontWeight.w600,
                              color: onSurface.withValues(alpha: 0.75),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
        // Own layer so page scrolling does not redraw the pie, plus the
        // slow ambient shimmer like the bar charts.
        return ShimmerSweep(child: RepaintBoundary(child: chart));
      },
    );
  }
}
