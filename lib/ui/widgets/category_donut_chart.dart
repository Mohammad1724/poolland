import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/format_utils.dart';
import '../../core/haptics.dart';
import '../../core/localization.dart';
import '../design.dart';

/// One slice of the compact category donut.
class CategoryDonutSlice {
  const CategoryDonutSlice({
    required this.label,
    required this.amount,
    required this.share,
    required this.color,
    this.isOther = false,
  });

  final String label;
  final double amount;

  /// Fraction of the total, 0..1.
  final double share;
  final Color color;
  final bool isOther;
}

/// Prepared donut data: the top categories plus an aggregated «Other».
class CategoryDonutData {
  const CategoryDonutData({required this.slices, required this.total});

  final List<CategoryDonutSlice> slices;
  final double total;

  bool get isEmpty => slices.isEmpty || total <= 0;

  /// Index of the largest slice (the percent pill's default home), or
  /// null when there is nothing to show.
  int? get largestIndex => isEmpty ? null : 0;

  /// Slice colours live in the design tokens ([DonutColors]).
  static const List<Color> palette = DonutColors.palette;

  /// Aggregates [amountsByCategory] into the top [topCount] categories
  /// plus one «Other» slice for the rest, so the donut normally shows
  /// four slices like the approved mockup. Non-positive and non-finite
  /// amounts are dropped; shares are honest fractions of the total.
  static CategoryDonutData prepare(
    Map<String, double> amountsByCategory, {
    int topCount = 3,
    String otherLabel = 'Other',
  }) {
    final entries =
        amountsByCategory.entries
            .where((e) => e.value > 0 && e.value.isFinite)
            .toList()
          ..sort((a, b) {
            final byAmount = b.value.compareTo(a.value);
            return byAmount != 0 ? byAmount : a.key.compareTo(b.key);
          });
    final total = entries.fold<double>(0, (sum, e) => sum + e.value);
    if (entries.isEmpty || total <= 0) {
      return const CategoryDonutData(slices: [], total: 0);
    }
    final slices = <CategoryDonutSlice>[];
    final shown = entries.take(topCount).toList();
    for (var i = 0; i < shown.length; i++) {
      slices.add(
        CategoryDonutSlice(
          label: shown[i].key,
          amount: shown[i].value,
          share: shown[i].value / total,
          color: palette[i % palette.length],
        ),
      );
    }
    final rest = entries.skip(topCount).toList();
    if (rest.isNotEmpty) {
      final restTotal = rest.fold<double>(0, (sum, e) => sum + e.value);
      slices.add(
        CategoryDonutSlice(
          label: otherLabel,
          amount: restTotal,
          share: restTotal / total,
          color: palette[shown.length % palette.length],
          isOther: true,
        ),
      );
    }
    return CategoryDonutData(slices: slices, total: total);
  }
}

enum _DonutKind { expenses, incomes }

/// Compact category donut for the dashboard chart section, built to
/// Mohammadreza's approved mockup: ~138dp front-facing donut (no tilt,
/// no white highlight rings), thick ring, slightly rounded slice
/// corners, narrow white gaps, mild raised feel from a soft shadow and
/// a subtle per-slice gradient. Expenses/incomes toggle on top, legend
/// beside the donut, black percent pill on the largest (or selected)
/// slice, centre shows the total — or the tapped category.
class CategoryDonutChart extends StatefulWidget {
  const CategoryDonutChart({
    super.key,
    required this.expenseData,
    required this.incomeData,
  });

  /// Current-month totals by category name, as produced by
  /// `AppRepository.byCategory` (recorded expenses / recognized income).
  final Map<String, double> expenseData;
  final Map<String, double> incomeData;

  @override
  State<CategoryDonutChart> createState() => _CategoryDonutChartState();
}

class _CategoryDonutChartState extends State<CategoryDonutChart>
    with SingleTickerProviderStateMixin {
  /// Approved size on normal phones: 138dp donut in a 150dp box.
  /// On very narrow screens the box shrinks (see build) so the legend
  /// keeps room instead of overflowing the card.
  static const double _maxBoxSize = 150;

  _DonutKind _kind = _DonutKind.expenses;
  int? _selected;
  late final AnimationController _sweep;
  bool _sweepStarted = false;

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
      value: Motion.motionEnabled ? 0 : 1,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sweepStarted) return;
    _sweepStarted = true;
    if (Motion.on(context)) {
      _sweep.forward();
    } else {
      _sweep.value = 1;
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  CategoryDonutData get _data => CategoryDonutData.prepare(
    _kind == _DonutKind.expenses ? widget.expenseData : widget.incomeData,
  );

  void _setKind(_DonutKind kind) {
    if (kind == _kind) return;
    Haptics.selection();
    setState(() {
      _kind = kind;
      _selected = null;
    });
    if (Motion.on(context)) {
      _sweep.forward(from: 0);
    } else {
      _sweep.value = 1;
    }
  }

  void _toggleSlice(int index) {
    Haptics.selection();
    setState(() => _selected = _selected == index ? null : index);
  }

  void _onDonutTap(
    TapDownDetails details,
    CategoryDonutData data,
    double boxSize,
  ) {
    if (data.isEmpty) return;
    final center = Offset(boxSize / 2, boxSize / 2);
    final delta = details.localPosition - center;
    final radius = delta.distance;
    final outer = (boxSize - 12) / 2;
    final inner = outer - 26;
    if (radius < inner - 10 || radius > outer + 10) return;
    // Fraction clockwise from the top, matching the painter.
    var fraction = (math.atan2(delta.dy, delta.dx) + math.pi / 2) / (2 * math.pi);
    fraction = fraction - fraction.floorToDouble();
    var cumulative = 0.0;
    for (var i = 0; i < data.slices.length; i++) {
      cumulative += data.slices[i].share;
      if (fraction <= cumulative || i == data.slices.length - 1) {
        _toggleSlice(i);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final selected =
        (_selected != null && _selected! < data.slices.length)
            ? _selected
            : null;
    final pillIndex = selected ?? data.largestIndex;
    final isExpenses = _kind == _DonutKind.expenses;
    final centerLabel = selected != null
        ? data.slices[selected].label.tr
        : (isExpenses ? 'Total expenses' : 'Total incomes').tr;
    final centerAmount = selected != null
        ? data.slices[selected].amount
        : data.total;
    final summary = data.isEmpty
        ? 'No transactions this month'.tr
        : 'Category donut. {label}: {amount}, {percent}.'.trArgs({
            'label': centerLabel,
            'amount': Fmt.compactMoney(centerAmount, symbol: ''),
            'percent': Fmt.percent(
              pillIndex == null ? 0 : data.slices[pillIndex].share,
            ),
          });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toggle(context),
        const SizedBox(height: 6),
        Semantics(
          container: true,
          label: summary,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Full approved size when there is room; shrink the
              // donut (never below 112dp box) on narrow phones so
              // donut + legend fit without overflow at large text.
              final boxSize = constraints.maxWidth >= 340
                  ? _maxBoxSize
                  : (constraints.maxWidth * 0.44).clamp(112.0, _maxBoxSize);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _donut(
                    context,
                    data,
                    pillIndex,
                    centerLabel,
                    centerAmount,
                    boxSize,
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: _legend(context, data, selected)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _toggle(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget option(_DonutKind kind, String label) {
      final active = _kind == kind;
      return Expanded(
        child: Semantics(
          inMutuallyExclusiveGroup: true,
          button: true,
          selected: active,
          label: label.tr,
          child: InkWell(
            key: ValueKey('donut_toggle_${kind.name}'),
            borderRadius: BorderRadius.circular(99),
            onTap: () => _setKind(kind),
            child: Container(
              constraints: const BoxConstraints(minHeight: Taps.minHeight),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? scheme.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(99),
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.07),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Text(
                label.tr,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                  color: active
                      ? scheme.onSurface
                      : scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        children: [
          option(_DonutKind.expenses, 'Expenses'),
          option(_DonutKind.incomes, 'Incomes'),
        ],
      ),
    );
  }

  Widget _donut(
    BuildContext context,
    CategoryDonutData data,
    int? pillIndex,
    String centerLabel,
    double centerAmount,
    double boxSize,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: boxSize,
      height: boxSize,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('category_donut'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) => _onDonutTap(details, data, boxSize),
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (context, _) => CustomPaint(
                  painter: _DonutPainter(
                    donutSize: boxSize - 12,
                    data: data,
                    progress: Curves.easeOutCubic.transform(_sweep.value),
                    emptyColor: scheme.surfaceContainerHighest,
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: SizedBox(
              width: (boxSize * 0.56).clamp(64.0, 84.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    centerLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                  Text(
                    Fmt.compactMoney(centerAmount, symbol: ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.title,
                      fontWeight: FontWeight.w900,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (pillIndex != null) _percentPill(data, pillIndex, boxSize),
        ],
      ),
    );
  }

  Widget _percentPill(CategoryDonutData data, int index, double boxSize) {
    var startFraction = 0.0;
    for (var i = 0; i < index; i++) {
      startFraction += data.slices[i].share;
    }
    final midFraction = startFraction + data.slices[index].share / 2;
    final angle = -math.pi / 2 + midFraction * 2 * math.pi;
    final radius = (boxSize - 12) / 2 + 1;
    final x = boxSize / 2 + radius * math.cos(angle);
    final y = boxSize / 2 + radius * math.sin(angle);
    return Positioned(
      left: (x - 25).clamp(0.0, boxSize - 50),
      top: (y - 11).clamp(0.0, boxSize - 22),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: DonutColors.percentPill,
          borderRadius: BorderRadius.circular(99),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Text(
          Fmt.percent(data.slices[index].share),
          style: const TextStyle(
            fontSize: FontSizes.caption,
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _legend(
    BuildContext context,
    CategoryDonutData data,
    int? selected,
  ) {
    final scheme = Theme.of(context).colorScheme;
    if (data.isEmpty) {
      return Text(
        'No transactions this month'.tr,
        style: TextStyle(
          fontSize: FontSizes.body,
          color: scheme.onSurface.withValues(alpha: 0.65),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < data.slices.length; i++)
          Semantics(
            button: true,
            selected: selected == i,
            label:
                '${data.slices[i].label.tr} ${Fmt.percent(data.slices[i].share)}',
            child: InkWell(
              key: ValueKey('donut_legend_$i'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => _toggleSlice(i),
              child: Container(
                constraints: const BoxConstraints(minHeight: Taps.minHeight),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: selected == i
                      ? data.slices[i].color.withValues(alpha: 0.12)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: data.slices[i].color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        data.slices[i].label.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: selected == i
                              ? FontWeight.w800
                              : FontWeight.w500,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                    Text(
                      Fmt.percent(data.slices[i].share),
                      style: TextStyle(
                        fontSize: FontSizes.body,
                        fontWeight: FontWeight.w800,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter({
    required this.donutSize,
    required this.data,
    required this.progress,
    required this.emptyColor,
  });

  final double donutSize;
  final CategoryDonutData data;
  final double progress;
  final Color emptyColor;

  double get _thickness => (donutSize * 26 / 138).clamp(20.0, 26.0);
  static const double _gapAngle = 0.045; // narrow white gap between slices
  static const double _cornerRadius = 6;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outer = donutSize / 2;
    final inner = outer - _thickness;
    if (data.isEmpty) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = _thickness
        ..color = emptyColor;
      canvas.drawCircle(center, (outer + inner) / 2, paint);
      return;
    }
    var startFraction = 0.0;
    for (final slice in data.slices) {
      final visible = ((progress - startFraction) / slice.share).clamp(
        0.0,
        1.0,
      );
      if (visible > 0) {
        final startAngle = -math.pi / 2 + startFraction * 2 * math.pi;
        final sweepAngle = slice.share * 2 * math.pi * visible;
        final path = _sectorPath(
          center,
          outer,
          inner,
          startAngle,
          sweepAngle,
          single: data.slices.length == 1,
        );
        // Mild raised feel: one soft shadow under each slice.
        canvas.drawShadow(
          path,
          Colors.black.withValues(alpha: 0.35),
          4,
          false,
        );
        final paint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(slice.color, Colors.white, 0.28)!,
              slice.color,
              Color.lerp(slice.color, Colors.black, 0.10)!,
            ],
            stops: const [0, 0.55, 1],
          ).createShader(Rect.fromCircle(center: center, radius: outer));
        canvas.drawPath(path, paint);
      }
      startFraction += slice.share;
    }
  }

  Path _sectorPath(
    Offset center,
    double outer,
    double inner,
    double startAngle,
    double sweepAngle, {
    required bool single,
  }) {
    if (single && sweepAngle >= 2 * math.pi - 0.001) {
      return Path()
        ..fillType = PathFillType.evenOdd
        ..addOval(Rect.fromCircle(center: center, radius: outer))
        ..addOval(Rect.fromCircle(center: center, radius: inner));
    }
    final gap = math.min(_gapAngle, sweepAngle / 3);
    final start = startAngle + gap / 2;
    final sweep = sweepAngle - gap;
    final end = start + sweep;
    final corner = math.min(_cornerRadius, sweep * inner / 3);
    final outerInset = corner / outer;
    final innerInset = corner / inner;

    Offset point(double radius, double angle) =>
        center + Offset(radius * math.cos(angle), radius * math.sin(angle));

    final path = Path()
      ..moveTo(
        point(outer, start + outerInset).dx,
        point(outer, start + outerInset).dy,
      )
      ..arcTo(
        Rect.fromCircle(center: center, radius: outer),
        start + outerInset,
        sweep - 2 * outerInset,
        false,
      )
      ..quadraticBezierTo(
        point(outer, end).dx,
        point(outer, end).dy,
        point(outer - corner, end).dx,
        point(outer - corner, end).dy,
      )
      ..lineTo(point(inner + corner, end).dx, point(inner + corner, end).dy)
      ..quadraticBezierTo(
        point(inner, end).dx,
        point(inner, end).dy,
        point(inner, end - innerInset).dx,
        point(inner, end - innerInset).dy,
      )
      ..arcTo(
        Rect.fromCircle(center: center, radius: inner),
        end - innerInset,
        -(sweep - 2 * innerInset),
        false,
      )
      ..quadraticBezierTo(
        point(inner, start).dx,
        point(inner, start).dy,
        point(inner + corner, start).dx,
        point(inner + corner, start).dy,
      )
      ..lineTo(
        point(outer - corner, start).dx,
        point(outer - corner, start).dy,
      )
      ..quadraticBezierTo(
        point(outer, start).dx,
        point(outer, start).dy,
        point(outer, start + outerInset).dx,
        point(outer, start + outerInset).dy,
      )
      ..close();
    return path;
  }

  @override
  bool shouldRepaint(_DonutPainter old) =>
      old.donutSize != donutSize ||
      old.data != data ||
      old.progress != progress ||
      old.emptyColor != emptyColor;
}
