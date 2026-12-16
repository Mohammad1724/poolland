import 'dart:async';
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
/// beside the donut. No percent pill sits on the chart: the centre
/// shows the total, and tapping a slice (or legend row) briefly shows
/// that category's name, amount and percent for three seconds.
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

  /// Last tapped slice, retained while the selection emphasis fades
  /// back out so the ring can settle instead of snapping to normal.
  int? _lastSelected;

  /// Reverts a tapped category back to the total after three seconds,
  /// per Mohammadreza's request; cancelled on toggle/dispose/re-tap.
  Timer? _selectionTimer;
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
  void didUpdateWidget(CategoryDonutChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expenseData != widget.expenseData ||
        oldWidget.incomeData != widget.incomeData) {
      _clearSelection();
    }
  }

  @override
  void dispose() {
    _selectionTimer?.cancel();
    _sweep.dispose();
    super.dispose();
  }

  CategoryDonutData get _data => CategoryDonutData.prepare(
    _kind == _DonutKind.expenses ? widget.expenseData : widget.incomeData,
  );

  void _setKind(_DonutKind kind) {
    if (kind == _kind) return;
    Haptics.selection();
    _selectionTimer?.cancel();
    _selectionTimer = null;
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

  void _clearSelection() {
    _selectionTimer?.cancel();
    _selectionTimer = null;
    _selected = null;
  }

  void _toggleSlice(int index) {
    Haptics.selection();
    if (_selected == index) {
      // Tapping the same slice again dismisses immediately.
      setState(_clearSelection);
      return;
    }
    _selectionTimer?.cancel();
    setState(() {
      _selected = index;
      _lastSelected = index;
    });
    _selectionTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() {
        _selected = null;
        _selectionTimer = null;
      });
    });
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
    final isExpenses = _kind == _DonutKind.expenses;
    final centerLabel = selected != null
        ? data.slices[selected].label.tr
        : (isExpenses ? 'Total expenses' : 'Total incomes').tr;
    final centerAmount = selected != null
        ? data.slices[selected].amount
        : data.total;
    final summary = data.isEmpty
        ? 'No transactions this month'.tr
        : selected != null
        ? 'Category donut. {label}: {amount}, {percent}.'.trArgs({
            'label': centerLabel,
            'amount': Fmt.compactMoney(centerAmount, symbol: ''),
            'percent': Fmt.percent(data.slices[selected].share),
          })
        : '$centerLabel: ${Fmt.compactMoney(centerAmount, symbol: '')}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toggle(context),
        const SizedBox(height: 4),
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
                    selected,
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
              // Visual 40dp; container padding brings the row to the 48dp target.
              constraints: const BoxConstraints(minHeight: 40),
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
    int? selected,
    String centerLabel,
    double centerAmount,
    double boxSize,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final selectedColor = selected == null
        ? null
        : _readableSliceColor(data.slices[selected].color, scheme.brightness);
    final donutSize = boxSize - 12;
    final thickness = (donutSize * 26 / 138).clamp(20.0, 26.0);
    final innerDiameter = donutSize - thickness * 2;
    return SizedBox(
      width: boxSize,
      height: boxSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('category_donut'),
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) => _onDonutTap(details, data, boxSize),
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (context, _) => TweenAnimationBuilder<double>(
                  // Short emphasis transition; instant under
                  // reduced motion (and in widget tests).
                  tween: Tween<double>(end: selected == null ? 0 : 1),
                  duration: Motion.on(context)
                      ? Motion.quick
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  builder: (context, emphasis, _) => CustomPaint(
                    key: const ValueKey('donut_painter'),
                    painter: CategoryDonutPainter(
                      donutSize: donutSize,
                      data: data,
                      progress: Curves.easeOutCubic.transform(_sweep.value),
                      emptyColor: scheme.surfaceContainerHighest,
                      selectedIndex: emphasis > 0
                          ? (selected ?? _lastSelected)
                          : null,
                      selectionEmphasis: emphasis,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Center(
            child: SizedBox(
              key: const ValueKey('donut_center'),
              // Stay inside the actual hole with padding on both
              // sides, even when the selected slice grows inward:
              // centre text can never slide under the ring.
              width: (innerDiameter - 18).clamp(44.0, 70.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected == null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        centerLabel,
                        key: const ValueKey('donut_center_label'),
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          height: 1.2,
                          color: scheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    )
                  else
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          key: const ValueKey('donut_center_dot'),
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(top: 3),
                          decoration: BoxDecoration(
                            color: data.slices[selected].color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            centerLabel,
                            key: const ValueKey('donut_center_label'),
                            // Long names wrap inside the hole
                            // («حمل‌ونقل و سوخت» on two lines)
                            // instead of running under the slices.
                            maxLines: 2,
                            softWrap: true,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: FontSizes.caption,
                              height: 1.15,
                              fontWeight: FontWeight.w900,
                              color: selectedColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    // Force LTR so a Persian decimal reads «۶۱·۱»,
                    // not reversed as «۱۰۶۱» inside the RTL centre.
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        _centerAmountParts(centerAmount).$1,
                        key: const ValueKey('donut_center_amount'),
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: FontSizes.headline,
                          height: 1.15,
                          fontWeight: FontWeight.w900,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  if (_centerAmountParts(centerAmount).$2.isNotEmpty)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _centerAmountParts(centerAmount).$2,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          height: 1.2,
                          color: scheme.onSurface.withValues(alpha: 0.65),
                        ),
                      ),
                    ),
                  // Percent appears only while a category is tapped
                  // (three seconds); never as a pill on the chart.
                  if (selected != null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          Fmt.percent(data.slices[selected].share),
                          key: const ValueKey('donut_center_percent'),
                          textDirection: TextDirection.ltr,
                          maxLines: 1,
                          softWrap: false,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            height: 1.2,
                            fontWeight: FontWeight.w900,
                            color: selectedColor,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Slice colour adjusted only in lightness so centre/legend text
  /// stays readable in both themes while clearly matching the slice:
  /// darker on light cards, lighter on dark cards.
  Color _readableSliceColor(Color color, Brightness brightness) {
    final hsl = HSLColor.fromColor(color);
    final lightness = brightness == Brightness.light
        ? math.min(hsl.lightness, 0.36)
        : math.max(hsl.lightness, 0.70);
    return hsl.withLightness(lightness).toColor();
  }

  /// Centre amount as (number, unit): one decimal and the unit on its
  /// own line, so «۶۱·۱ / میلیون» always fits the inner circle with
  /// no ellipsis. Persian decimal is a centred dot (see Fmt.percent).
  (String, String) _centerAmountParts(double amount) {
    final v = amount.abs();
    final (scaled, unitKey) = v >= 1000000000
        ? (v / 1000000000, 'billion')
        : v >= 1000000
        ? (v / 1000000, 'million')
        : v >= 1000
        ? (v / 1000, 'thousand')
        : (v, '');
    var number = unitKey.isEmpty
        ? Fmt.number(scaled)
        : Fmt.number(scaled, decimals: 1);
    if (Fmt.usePersianDigits) number = number.replaceAll('٫', '·');
    // Drop a trailing zero decimal: «۶۳·۰» reads as «۶۳».
    for (final suffix in ['·۰', '.0']) {
      if (number.endsWith(suffix)) {
        number = number.substring(0, number.length - suffix.length);
      }
    }
    final sign = amount < 0 ? '−' : '';
    return ('$sign$number', unitKey.isEmpty ? '' : unitKey.tr);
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
              child: AnimatedOpacity(
                // Unselected rows step back while one category is
                // showing, mirroring the dimmed slices.
                opacity: selected == null || selected == i ? 1 : 0.5,
                duration: Motion.on(context) ? Motion.quick : Duration.zero,
                child: AnimatedContainer(
                  key: ValueKey('donut_legend_surface_$i'),
                  duration: Motion.on(context) ? Motion.quick : Duration.zero,
                  constraints: const BoxConstraints(minHeight: 42),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: selected == i
                        ? data.slices[i].color.withValues(
                            alpha: scheme.brightness == Brightness.dark
                                ? 0.24
                                : 0.18,
                          )
                        : Colors.transparent,
                    border: Border.all(
                      color: selected == i
                          ? data.slices[i].color.withValues(alpha: 0.8)
                          : Colors.transparent,
                      width: 1.5,
                    ),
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
                          key: ValueKey('donut_legend_name_$i'),
                          // Long names wrap to a second line instead of
                          // truncating («اینترنت و ابزارهای...»).
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            height: 1.25,
                            fontWeight: selected == i
                                ? FontWeight.w900
                                : FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Fixed percent column: the percent never glues
                      // itself to the category name.
                      SizedBox(
                        width: 56,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            Fmt.percent(data.slices[i].share),
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.end,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: FontSizes.body,
                              fontWeight: FontWeight.w900,
                              color: selected == i
                                  ? _readableSliceColor(
                                      data.slices[i].color,
                                      scheme.brightness,
                                    )
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Donut painter. Public so widget tests can assert the selection
/// emphasis state (which slice, how strongly) without pixel checks.
class CategoryDonutPainter extends CustomPainter {
  const CategoryDonutPainter({
    required this.donutSize,
    required this.data,
    required this.progress,
    required this.emptyColor,
    this.selectedIndex,
    this.selectionEmphasis = 0,
  });

  final double donutSize;
  final CategoryDonutData data;
  final double progress;
  final Color emptyColor;

  /// Slice currently emphasised, or null when showing the total.
  final int? selectedIndex;

  /// 0 = normal ring, 1 = selected slice raised/thickened and the
  /// other slices dimmed. Animated by the widget.
  final double selectionEmphasis;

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
    final emphasis = selectionEmphasis.clamp(0.0, 1.0);
    // Draw the selected slice last so its raised edge sits above the
    // dimmed neighbours instead of being covered by them.
    final order = [
      for (var i = 0; i < data.slices.length; i++)
        if (i != selectedIndex) i,
      if (selectedIndex != null && selectedIndex! < data.slices.length)
        selectedIndex!,
    ];
    final startFractions = <double>[];
    var fraction = 0.0;
    for (final slice in data.slices) {
      startFractions.add(fraction);
      fraction += slice.share;
    }
    for (final index in order) {
      final slice = data.slices[index];
      final startFraction = startFractions[index];
      final visible = ((progress - startFraction) / slice.share).clamp(
        0.0,
        1.0,
      );
      if (visible <= 0) continue;
      final isSelected = index == selectedIndex;
      final startAngle = -math.pi / 2 + startFraction * 2 * math.pi;
      final sweepAngle = slice.share * 2 * math.pi * visible;
      // Selected slice: nudged outward along its mid-angle and
      // thickened both ways, within the box's 6dp padding.
      final midAngle = startAngle + slice.share * math.pi;
      final sliceCenter = isSelected
          ? center +
                Offset(math.cos(midAngle), math.sin(midAngle)) *
                    (3 * emphasis)
          : center;
      final sliceOuter = outer + (isSelected ? 2 * emphasis : 0);
      final sliceInner = inner - (isSelected ? 3 * emphasis : 0);
      final path = _sectorPath(
        sliceCenter,
        sliceOuter,
        sliceInner,
        startAngle,
        sweepAngle,
        single: data.slices.length == 1,
      );
      // Unselected slices fade to ~35% while one is showing.
      final alpha = selectedIndex == null || isSelected
          ? 1.0
          : 1 - 0.65 * emphasis;
      // Mild raised feel: one soft shadow under each slice, deeper
      // under the selected one, fainter under dimmed ones.
      canvas.drawShadow(
        path,
        Colors.black.withValues(
          alpha: (isSelected ? 0.35 + 0.2 * emphasis : 0.35) * alpha,
        ),
        isSelected ? 4 + 3 * emphasis : 4,
        false,
      );
      Color shade(Color color) => color.withValues(alpha: alpha);
      final paint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            shade(Color.lerp(slice.color, Colors.white, 0.28)!),
            shade(slice.color),
            shade(Color.lerp(slice.color, Colors.black, 0.10)!),
          ],
          stops: const [0, 0.55, 1],
        ).createShader(
          Rect.fromCircle(center: sliceCenter, radius: sliceOuter),
        );
      canvas.drawPath(path, paint);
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
  bool shouldRepaint(CategoryDonutPainter old) =>
      old.donutSize != donutSize ||
      old.data != data ||
      old.progress != progress ||
      old.emptyColor != emptyColor ||
      old.selectedIndex != selectedIndex ||
      old.selectionEmphasis != selectionEmphasis;
}
