import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:material_ui/material_ui.dart';

import '../../core/format_utils.dart';
import '../../core/haptics.dart';
import '../../core/localization.dart';
import '../design.dart';
import '../motion_kit.dart';
import 'widgets.dart';

/// One category inside the aggregated «Other» slice, retained so
/// tapping «Other» can list exactly what was folded into it.
class CategoryDonutEntry {
  const CategoryDonutEntry({
    required this.label,
    required this.amount,
    required this.share,
  });

  final String label;
  final double amount;

  /// Fraction of the overall total, 0..1 (same basis as slice shares).
  final double share;
}

/// One slice of the compact category donut.
class CategoryDonutSlice {
  const CategoryDonutSlice({
    required this.label,
    required this.amount,
    required this.share,
    required this.color,
    this.isOther = false,
    this.breakdown = const [],
  });

  final String label;
  final double amount;

  /// Fraction of the total, 0..1.
  final double share;
  final Color color;
  final bool isOther;

  /// For the «Other» slice: the aggregated categories, largest first.
  /// Empty for ordinary slices.
  final List<CategoryDonutEntry> breakdown;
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
          // Entries are already sorted largest first; keep them so
          // the «Other» sheet lists the real aggregated categories.
          breakdown: [
            for (final e in rest)
              CategoryDonutEntry(
                label: e.key,
                amount: e.value,
                share: e.value / total,
              ),
          ],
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
/// only that category's amount for three seconds — its name and
/// percent already sit in the highlighted legend row, so repeating
/// them inside the circle would be redundant. Tapping the aggregated
/// «Other» slice instead opens a sheet listing the categories folded
/// into it, largest first, with amounts and percents. Swiping
/// horizontally on the card also switches expenses/incomes (the
/// toggle buttons remain); the page-level swipe keeps switching
/// personal/business and the bottom tabs stay tap-only.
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
    with TickerProviderStateMixin {
  /// Approved size on normal phones: 116dp donut in a 128dp box.
  /// The donut stepped down from 140 so long Persian category names
  /// («اینترنت و ابزارهای کاری») fit the legend in full on one line
  /// instead of ellipsizing away half the text.
  /// On very narrow screens the box shrinks (see build) so the legend
  /// keeps room instead of overflowing the card.
  static const double _maxBoxSize = 128;

  _DonutKind _kind = _DonutKind.expenses;
  int? _selected;

  /// Last tapped slice, retained while the selection emphasis fades
  /// back out so the ring can settle instead of snapping to normal.
  int? _lastSelected;

  /// Reverts a tapped category back to the total after three seconds,
  /// per Mohammadreza's request; cancelled on toggle/dispose/re-tap.
  Timer? _selectionTimer;

  /// Accumulated horizontal travel of a swipe that started on the
  /// chart card itself (hybrid gesture model: page swipe switches
  /// personal/business, card swipe switches expenses/incomes, bottom
  /// tabs stay tap-only). Reset on every drag start/end/cancel.
  double _kindDragDx = 0;
  late final AnimationController _sweep;

  /// Expenses/incomes switch transition: the whole chart row
  /// (donut, centre amount, legend, share bars) slides/fades in
  /// from the toggle side while the slices sweep. Without this the
  /// legend and centre swapped instantly and the switch read as
  /// having no animation at all on the phone.
  late final AnimationController _kindAnim;
  double _kindFromDx = 0;
  bool _sweepStarted = false;

  @override
  void initState() {
    super.initState();
    _sweep = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
      value: Motion.motionEnabled ? 0 : 1,
    );
    _kindAnim = AnimationController(
      vsync: this,
      duration: Motion.page,
      value: 1,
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
    // By value: parents rebuild with fresh map literals, and an identity
    // check cleared the selected slice on every unrelated rebuild.
    if (!mapEquals(oldWidget.expenseData, widget.expenseData) ||
        !mapEquals(oldWidget.incomeData, widget.incomeData)) {
      _clearSelection();
    }
  }

  @override
  void dispose() {
    _selectionTimer?.cancel();
    _sweep.dispose();
    _kindAnim.dispose();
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
    // Incoming kind enters from its toggle side: incomes sit left
    // in RTL (right in LTR), expenses the opposite.
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final toIncomes = kind == _DonutKind.incomes;
    _kindFromDx = toIncomes ? (rtl ? -28 : 28) : (rtl ? 28 : -28);
    setState(() {
      _kind = kind;
      _selected = null;
    });
    if (Motion.on(context)) {
      // Start after the frame that swaps the kind: forwarding
      // synchronously inside the tap/setState notifies the
      // AnimatedBuilders mid-gesture and can surface as framework
      // exceptions; post-frame the new row is mounted and both
      // controllers tick cleanly to completion.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _kind != kind) return;
        _sweep.duration = Motion.page;
        _sweep.forward(from: 0);
        _kindAnim.forward(from: 0);
      });
    } else {
      _sweep.value = 1;
      _kindAnim.value = 1;
    }
  }

  /// Card swipe: only a deliberate horizontal drag switches kind —
  /// at least 28dp of travel, or a fast fling with real travel — so
  /// taps on slices,
  /// legend rows and the toggle, and vertical page scrolling, are
  /// never hijacked. Direction pulls the page content with the
  /// finger (user, 2026-12-19: the old mapping felt reversed):
  /// in RTL swiping right lands on incomes and swiping left
  /// returns to expenses; LTR mirrors it.
  /// At the already-selected end _setKind is a no-op (no haptic).
  void _onKindDragStart(DragStartDetails details) => _kindDragDx = 0;

  void _onKindDragUpdate(DragUpdateDetails details) =>
      _kindDragDx += details.delta.dx;

  void _onKindDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final direction = _kindDragDx.abs() >= 28
        ? _kindDragDx.sign
        : _kindDragDx.abs() >= 16 && velocity.abs() >= 350
        ? velocity.sign
        : 0.0;
    _kindDragDx = 0;
    if (direction == 0) return;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final toIncomes = isRtl ? direction > 0 : direction < 0;
    _setKind(toIncomes ? _DonutKind.incomes : _DonutKind.expenses);
  }

  void _onKindDragCancel() => _kindDragDx = 0;

  void _clearSelection() {
    _selectionTimer?.cancel();
    _selectionTimer = null;
    _selected = null;
  }

  void _toggleSlice(int index, CategoryDonutData data) {
    Haptics.selection();
    final slice = data.slices[index];
    if (slice.isOther && slice.breakdown.isNotEmpty) {
      // «Other» opens its breakdown sheet instead of the 3-second
      // centre amount; clear any running selection first so no timer
      // fires behind the sheet.
      setState(_clearSelection);
      showLedgerSheet<void>(
        context,
        builder: (_) => _OtherBreakdownSheet(
          titleKey: _kind == _DonutKind.expenses
              ? 'Other expenses'
              : 'Other incomes',
          slice: slice,
        ),
      );
      return;
    }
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
    TapUpDetails details,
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
        _toggleSlice(i, data);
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
    // The centre label is only the total's label: while a category is
    // tapped the centre shows just its amount (name/percent live in
    // the highlighted legend row). The semantics summary still names
    // the category, amount and percent for screen readers.
    final centerLabel = (isExpenses ? 'Total expenses' : 'Total incomes').tr;
    final centerAmount = selected != null
        ? data.slices[selected].amount
        : data.total;
    final summary = data.isEmpty
        ? 'No transactions this month'.tr
        : selected != null
        ? 'Category donut. {label}: {amount}, {percent}.'.trArgs({
            'label': data.slices[selected].label.tr,
            'amount': Fmt.compactMoney(centerAmount, symbol: ''),
            'percent': Fmt.percent(data.slices[selected].share),
          })
        : '$centerLabel: ${Fmt.compactMoney(centerAmount, symbol: '')}';

    // Expense vs income must read at a glance: the whole chart panel
    // carries a soft red glow for expenses and a soft green glow for
    // incomes (semantic colours, animated between the two), so the
    // two states can never be confused even before reading the toggle.
    final semantic = SemanticColors.of(context);
    final kindColor = isExpenses ? semantic.expense : semantic.revenue;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // The card's own horizontal-drag recognizer is innermost in the
    // gesture arena, so a swipe starting on the chart switches
    // expenses/incomes instead of the dashboard's personal/business
    // page swipe; vertical drags still belong to page scrolling.
    return GestureDetector(
      key: const ValueKey('donut_kind_swipe'),
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _onKindDragStart,
      onHorizontalDragUpdate: _onKindDragUpdate,
      onHorizontalDragEnd: _onKindDragEnd,
      onHorizontalDragCancel: _onKindDragCancel,
      child: AnimatedContainer(
        key: const ValueKey('donut_glow_panel'),
        duration: Motion.on(context) ? Motion.quick : Duration.zero,
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
        decoration: BoxDecoration(
          // Barely-there fill: the border + shadow carry the glow.
          // A stronger fill turned the whole panel solid green/red
          // in dark theme and fought the legend text.
          color: kindColor.withValues(alpha: dark ? 0.06 : 0.04),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: kindColor.withValues(alpha: dark ? 0.55 : 0.45),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: kindColor.withValues(alpha: dark ? 0.26 : 0.20),
              blurRadius: 22,
              spreadRadius: -2,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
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
                  // With only one or two categories the full-size ring
                  // left the card mostly empty, so it steps down.
                  final countBox = data.slices.length <= 1
                      ? 108.0
                      : data.slices.length == 2
                      ? 120.0
                      : _maxBoxSize;
                  final boxSize = constraints.maxWidth >= 320
                      ? countBox
                      : (constraints.maxWidth * 0.40).clamp(100.0, countBox);
                  // Animated box: switching between 1/2/4 slices
                  // changes the donut size; it glides instead of
                  // jumping. (No AnimatedSize here: inside this
                  // LayoutBuilder it mutates during performLayout.)
                  return AnimatedBuilder(
                      animation: _kindAnim,
                      builder: (context, child) {
                        final t = Curves.easeOutCubic.transform(
                          _kindAnim.value,
                        );
                        return Opacity(
                          key: const ValueKey('donut_kind_transition'),
                          opacity: 0.25 + 0.75 * t,
                          child: Transform.translate(
                            offset: Offset(_kindFromDx * (1 - t), 0),
                            child: child,
                          ),
                        );
                      },
                      child: TweenAnimationBuilder<double>(
                        tween: Tween<double>(end: boxSize),
                        duration: Motion.on(context)
                            ? Motion.page
                            : Duration.zero,
                        curve: Curves.easeOutCubic,
                        builder: (context, animatedBox, _) => Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            _donut(
                              context,
                              data,
                              selected,
                              centerLabel,
                              centerAmount,
                              animatedBox,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _legend(context, data, selected),
                            ),
                          ],
                        ),
                      ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggle(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = SemanticColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget option(_DonutKind kind, String label) {
      final active = _kind == kind;
      // The selected segment carries its kind's colour — red for
      // expenses, green for incomes — matching the panel glow.
      final kindColor = kind == _DonutKind.expenses
          ? semantic.expense
          : semantic.revenue;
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
            child: AnimatedContainer(
              key: ValueKey('donut_toggle_surface_${kind.name}'),
              duration: Motion.on(context) ? Motion.quick : Duration.zero,
              curve: Curves.easeOutCubic,
              // Full 48dp hit area; the outer container no longer
              // pads vertically, so the pill itself is the target.
              constraints: const BoxConstraints(minHeight: Taps.minHeight),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active
                    ? kindColor.withValues(alpha: dark ? 0.24 : 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(99),
                border: Border.all(
                  color: active
                      ? kindColor.withValues(alpha: 0.55)
                      : Colors.transparent,
                  width: 1.2,
                ),
                boxShadow: active
                    ? [
                        BoxShadow(
                          color: kindColor.withValues(alpha: 0.22),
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
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active
                      ? kindColor
                      : scheme.onSurface.withValues(alpha: 0.78),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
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
    final thickness = (donutSize * 26 / 138).clamp(18.0, 26.0);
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
              onTapUp: (details) => _onDonutTap(details, data, boxSize),
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (context, _) => TweenAnimationBuilder<double>(
                  // Short emphasis transition; instant under
                  // reduced motion (and in widget tests). A single
                  // slice never pops/thickens: with nothing to dim
                  // the full ring just looked swollen — the legend
                  // highlight and centre amount carry the tap.
                  tween: Tween<double>(
                    end: selected == null || data.slices.length <= 1 ? 0 : 1,
                  ),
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
              width: (innerDiameter - 16).clamp(40.0, 70.0),
              // Centre amount counts between totals on a kind
              // switch (and to a tapped slice), instead of swapping
              // digits instantly; instant under reduced motion.
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: centerAmount),
                duration: Motion.on(context) ? Motion.page : Duration.zero,
                curve: Curves.easeOutCubic,
                builder: (context, animatedAmount, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Default centre carries the total's label; a tapped
                  // category shows only its amount below — no name,
                  // percent or dot repeated inside the circle.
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
                          color: SemanticColors.of(context).muted,
                        ),
                      ),
                    ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    // Force LTR so a Persian decimal reads «۶۱·۱»,
                    // not reversed as «۱۰۶۱» inside the RTL centre.
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        _centerAmountParts(animatedAmount).$1,
                        key: const ValueKey('donut_center_amount'),
                        textDirection: TextDirection.ltr,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          // Slightly larger and in the slice's readable
                          // colour while tapped, tying the amount to
                          // the popped segment and legend row.
                          fontSize:
                              selected == null || data.slices.length <= 1
                              ? FontSizes.headline
                              : FontSizes.display,
                          height: 1.15,
                          fontWeight: FontWeight.w700,
                          color: selectedColor ?? scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  if (_centerAmountParts(animatedAmount).$2.isNotEmpty)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _centerAmountParts(animatedAmount).$2,
                        maxLines: 1,
                        softWrap: false,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          height: 1.2,
                          color: SemanticColors.of(context).muted,
                        ),
                      ),
                    ),
                ],
                ),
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
          color: SemanticColors.of(context).muted,
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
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
              onTap: () => _toggleSlice(i, data),
              child: AnimatedOpacity(
                // Unselected rows step back while one category is
                // showing, mirroring the dimmed slices.
                opacity: selected == null || selected == i ? 1 : 0.5,
                duration: Motion.on(context) ? Motion.quick : Duration.zero,
                child: AnimatedContainer(
                  key: ValueKey('donut_legend_surface_$i'),
                  duration: Motion.on(context) ? Motion.quick : Duration.zero,
                  // Every row the same height: one-line name, a thin
                  // share bar under it, percent chip pinned to the
                  // far edge. Two-line names made the legend look
                  // messy and uneven on the phone.
                  height: Taps.minHeight,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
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
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: data.slices[i].color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _legendName(
                              context,
                              data.slices[i].label.tr,
                              index: i,
                              selected: selected == i,
                            ),
                            const SizedBox(height: 4),
                            _shareBar(context, data.slices[i], index: i),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Percent chip pinned to the far edge of the
                      // legend (left in RTL): a soft tint of the
                      // slice colour with readable coloured text,
                      // aligned in one column down the legend.
                      Container(
                        key: ValueKey('donut_legend_percent_chip_$i'),
                        width: 56,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: data.slices[i].color.withValues(
                            alpha: scheme.brightness == Brightness.dark
                                ? 0.22
                                : 0.16,
                          ),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                            Fmt.percent(data.slices[i].share),
                            key: ValueKey('donut_legend_percent_$i'),
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: FontSizes.caption,
                              height: 1.2,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                              fontWeight: FontWeight.w700,
                              color: _readableSliceColor(
                                data.slices[i].color,
                                scheme.brightness,
                              ),
                            ),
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

  /// Thin share bar under the legend name: a faint track with a
  /// rounded fill in the slice colour whose width is the slice's
  /// honest share of the total, so relative size reads at a glance
  /// without doing percent maths. Animates when the share changes
  /// (toggle/data); instant under reduced motion and in tests.
  /// Dimming with the rest of the row comes from the row's
  /// [AnimatedOpacity] while another category is selected.
  Widget _shareBar(
    BuildContext context,
    CategoryDonutSlice slice, {
    required int index,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        return Container(
          key: ValueKey('donut_legend_share_track_$index'),
          height: 3,
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: slice.share.clamp(0.0, 1.0)),
              duration: Motion.on(context) ? Motion.quick : Duration.zero,
              curve: Curves.easeOutCubic,
              builder: (context, fraction, _) => Container(
                key: ValueKey('donut_legend_share_fill_$index'),
                width: constraints.maxWidth * fraction,
                height: 3,
                decoration: BoxDecoration(
                  color: slice.color,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Legend name on one line, shown IN FULL: the font auto-shrinks
  /// from [FontSizes.legendNameMax] down to [FontSizes.legendNameMin]
  /// to fit the available width (long names like «اینترنت و ابزارهای
  /// کاری» were ellipsizing to «اینترنت و ابزا...» — half the text
  /// invisible). Ellipsis is only the last resort below that floor.
  /// Measured with a [TextPainter] so the chosen size is exact, and
  /// every row keeps the same 44dp height whatever size it lands on.
  Widget _legendName(
    BuildContext context,
    String label, {
    required int index,
    required bool selected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final weight = selected ? FontWeight.w700 : FontWeight.w500;
    // Same family the Text will render with, or the measurement
    // below would use the wrong font's metrics.
    final family = DefaultTextStyle.of(context).style.fontFamily;
    TextStyle style(double size) => TextStyle(
      fontFamily: family,
      fontSize: size,
      height: 1.2,
      fontWeight: weight,
      color: scheme.onSurface,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        double measure(double size) {
          final painter = TextPainter(
            text: TextSpan(text: label, style: style(size)),
            maxLines: 1,
            textDirection: direction,
            textScaler: scaler,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        var size = FontSizes.legendNameMax;
        final fullWidth = measure(size);
        if (fullWidth > constraints.maxWidth && fullWidth > 0) {
          // Scale down proportionally, floored at the legend minimum.
          size = (size * constraints.maxWidth / fullWidth).clamp(
            FontSizes.legendNameMin,
            FontSizes.legendNameMax,
          );
        }
        final fits = measure(size) <= constraints.maxWidth + 0.5;
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            label,
            key: ValueKey('donut_legend_name_$index'),
            maxLines: 1,
            softWrap: false,
            overflow: fits ? TextOverflow.visible : TextOverflow.ellipsis,
            style: style(size),
          ),
        );
      },
    );
  }
}

/// Breakdown sheet for the aggregated «Other» slice: title and total
/// at the top, then every folded-in category largest first with its
/// amount and its percent of the overall total. The list scrolls
/// inside the sheet (capped at 70% of the screen) however many
/// categories were aggregated. Dismissal (drag down, tap outside,
/// back) is [showLedgerSheet]'s, like every sheet in the app.
class _OtherBreakdownSheet extends StatelessWidget {
  const _OtherBreakdownSheet({required this.titleKey, required this.slice});

  /// 'Other expenses' or 'Other incomes', matching the toggle.
  final String titleKey;
  final CategoryDonutSlice slice;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        key: const ValueKey('donut_other_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.7,
        ),
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(Radii.sheet),
          ),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: slice.color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    titleKey.tr,
                    key: const ValueKey('donut_other_title'),
                    style: TextStyle(
                      fontSize: FontSizes.headline,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                // Fixed percent column, same as the legend and rows.
                SizedBox(
                  width: 56,
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      Fmt.percent(slice.share),
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: FontSizes.body,
                        fontWeight: FontWeight.w700,
                        color: SemanticColors.of(context).muted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            MoneyText(
              slice.amount,
              key: const ValueKey('donut_other_total'),
              style: TextStyle(
                fontSize: FontSizes.title,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: slice.breakdown.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: scheme.onSurface.withValues(alpha: 0.08),
                ),
                itemBuilder: (context, i) {
                  final entry = slice.breakdown[i];
                  return Padding(
                    key: ValueKey('donut_other_row_$i'),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            // User category names as-is; .tr only maps
                            // known default names to the UI language.
                            entry.label.tr,
                            key: ValueKey('donut_other_name_$i'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: FontSizes.body,
                              height: 1.25,
                              fontWeight: FontWeight.w500,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        MoneyText(
                          entry.amount,
                          key: ValueKey('donut_other_amount_$i'),
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 56,
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              Fmt.percent(entry.share),
                              key: ValueKey('donut_other_percent_$i'),
                              textDirection: TextDirection.ltr,
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: FontSizes.body,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface.withValues(
                                  alpha: 0.65,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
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

  double get _thickness => (donutSize * 26 / 138).clamp(18.0, 26.0);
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
