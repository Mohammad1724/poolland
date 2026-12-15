import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/format_utils.dart';
import '../../core/jalali_utils.dart';
import '../../core/localization.dart';
import '../../core/money.dart';
import '../../data/ledger.dart';
import '../design.dart';

/// One signed stretch of the gap between the income and expense ribbons.
///
/// [sign] is 1 when income is above expense (surplus), -1 when expense is
/// above income (deficit), and 0 when the two are equal. A segment that
/// crosses from surplus to deficit is split at the crossing, so every
/// returned segment has one honest sign.
class MoneyRiverGapSegment {
  const MoneyRiverGapSegment({
    required this.startIndex,
    required this.endIndex,
    required this.startT,
    required this.endT,
    required this.sign,
  });

  final int startIndex;
  final int endIndex;

  /// Position inside the interval, 0 at [startIndex], 1 at [endIndex].
  final double startT;
  final double endT;
  final int sign;
}

/// Prepared data for [MoneyRiverChart].
///
/// Leading months where both income and expense are zero are trimmed:
/// they carried no information and wasted half the dashboard card on a
/// real phone. Interior zero months stay, because a quiet month between
/// busy ones is real information. When every month is zero, [points] is
/// empty and the chart renders its compact empty state.
class MoneyRiverData {
  const MoneyRiverData({
    required this.points,
    required this.maxValue,
    required this.gapSegments,
  });

  final List<MonthPoint> points;
  final double maxValue;
  final List<MoneyRiverGapSegment> gapSegments;

  bool get isEmpty => points.isEmpty;

  double incomeFraction(int index) =>
      maxValue <= 0 ? 0 : (points[index].income / maxValue).clamp(0.0, 1.0);

  double expenseFraction(int index) =>
      maxValue <= 0 ? 0 : (points[index].expense / maxValue).clamp(0.0, 1.0);

  static MoneyRiverData prepare(List<MonthPoint> input) {
    var first = 0;
    while (first < input.length &&
        input[first].income == 0 &&
        input[first].expense == 0) {
      first++;
    }
    if (first >= input.length) {
      return const MoneyRiverData(
        points: [],
        maxValue: 0,
        gapSegments: [],
      );
    }
    final points = input.sublist(first);
    var maxValue = 0.0;
    for (final point in points) {
      maxValue = math.max(maxValue, math.max(point.income, point.expense));
    }

    int signOf(double net) => net > 0 ? 1 : (net < 0 ? -1 : 0);
    final segments = <MoneyRiverGapSegment>[];
    for (var i = 0; i + 1 < points.length; i++) {
      final startNet = points[i].profit;
      final endNet = points[i + 1].profit;
      final startSign = signOf(startNet);
      final endSign = signOf(endNet);
      if (startSign == endSign || startNet == 0 || endNet == 0) {
        segments.add(
          MoneyRiverGapSegment(
            startIndex: i,
            endIndex: i + 1,
            startT: 0,
            endT: 1,
            sign: startSign != 0 ? startSign : endSign,
          ),
        );
      } else {
        // Linear crossing: net(t) = startNet + t * (endNet - startNet).
        final crossing = startNet / (startNet - endNet);
        segments
          ..add(
            MoneyRiverGapSegment(
              startIndex: i,
              endIndex: i + 1,
              startT: 0,
              endT: crossing,
              sign: startSign,
            ),
          )
          ..add(
            MoneyRiverGapSegment(
              startIndex: i,
              endIndex: i + 1,
              startT: crossing,
              endT: 1,
              sign: endSign,
            ),
          );
      }
    }

    return MoneyRiverData(
      points: points,
      maxValue: maxValue,
      gapSegments: segments,
    );
  }
}

/// «رود پول» — the money river.
///
/// Two smooth ribbons flow through the Jalali months, green for income
/// and red for expense. Time flows right-to-left (oldest month at the
/// right, current month at the left), matching the Persian reading
/// direction of the dashboard around it.
///
/// Amount encoding is honest and stated here so nobody has to guess:
/// a ribbon's vertical position is proportional to its amount against
/// one shared scale (higher = more money), and its thickness also grows
/// with the amount. The soft shade between the ribbons is green where
/// income is above expense and red where expense is above income, so
/// surplus and deficit read at a glance. There is deliberately no
/// y-axis and no headline total: tapping or dragging selects a month
/// and the summary row under the river states that month's exact
/// income, expense, and net.
class MoneyRiverChart extends StatefulWidget {
  const MoneyRiverChart({super.key, required this.points});

  final List<MonthPoint> points;

  @override
  State<MoneyRiverChart> createState() => _MoneyRiverChartState();
}

class _MoneyRiverChartState extends State<MoneyRiverChart>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 750),
    value: Motion.motionEnabled ? 0 : 1,
  );
  late final AnimationController _flow = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 7),
  );

  int? _selectedIndex;
  bool _appResumed = true;

  MoneyRiverData get _data => MoneyRiverData.prepare(widget.points);

  int get _selected {
    final data = _data;
    if (data.isEmpty) return 0;
    final selected = _selectedIndex;
    if (selected == null) return data.points.length - 1;
    return selected.clamp(0, data.points.length - 1);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  void _syncMotion() {
    if (!mounted) return;
    final animate = _appResumed && Motion.on(context);
    if (animate) {
      if (_enter.value < 1 && !_enter.isAnimating) _enter.forward();
      if (!_flow.isAnimating) _flow.repeat();
    } else {
      _enter.stop();
      _enter.value = 1;
      _flow.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _enter.dispose();
    _flow.dispose();
    super.dispose();
  }

  void _select(int index) {
    final data = _data;
    if (data.isEmpty) return;
    final next = index.clamp(0, data.points.length - 1);
    if (next == _selected) return;
    setState(() => _selectedIndex = next);
  }

  void _selectAt(double dx, double width) {
    final data = _data;
    if (data.isEmpty || width <= 0) return;
    if (data.points.length == 1) {
      _select(0);
      return;
    }
    // RTL time: index 0 is at the right edge, the latest at the left.
    final fraction = 1 - (dx / width).clamp(0.0, 1.0);
    _select((fraction * (data.points.length - 1)).round());
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final semantic = SemanticColors.of(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;

    if (data.isEmpty) {
      return Semantics(
        label: 'Income and expense chart'.tr,
        child: SizedBox(
          height: 76,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.waves_rounded,
                size: 20,
                color: onSurface.withValues(alpha: 0.45),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'No income or expense yet'.tr,
                  style: TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w600,
                    color: onSurface.withValues(alpha: 0.65),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final selected = _selected;
    final point = data.points[selected];
    final monthName = Fmt.monthName(J.of(point.monthStart).month);
    final totalIncome = data.points.fold<double>(0, (sum, p) => sum + p.income);
    final totalExpense = data.points.fold<double>(
      0,
      (sum, p) => sum + p.expense,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _legendDot(semantic.revenue, 'Income'),
            const SizedBox(width: 14),
            _legendDot(semantic.expense, 'Expense'),
            const Spacer(),
            Text(
              monthName,
              style: TextStyle(
                fontSize: FontSizes.caption,
                fontWeight: FontWeight.w800,
                color: onSurface.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Semantics(
          image: true,
          label: 'Money river. {month}: income {income}, expense {expense}, net {net}. Total income {totalIncome}, total expense {totalExpense}.'
              .trArgs({
                'month': monthName,
                'income': Money.text(point.income, compact: true),
                'expense': Money.text(point.expense, compact: true),
                'net': Money.text(point.profit, compact: true, signed: true),
                'totalIncome': Money.text(totalIncome, compact: true),
                'totalExpense': Money.text(totalExpense, compact: true),
              }),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) =>
                    _selectAt(details.localPosition.dx, width),
                onHorizontalDragStart: (details) =>
                    _selectAt(details.localPosition.dx, width),
                onHorizontalDragUpdate: (details) =>
                    _selectAt(details.localPosition.dx, width),
                child: SizedBox(
                  height: 158,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        bottom: 48,
                        child: AnimatedBuilder(
                          animation: Listenable.merge([_enter, _flow]),
                          builder: (context, _) => CustomPaint(
                            painter: _MoneyRiverPainter(
                              data: data,
                              selectedIndex: selected,
                              incomeColor: semantic.revenue,
                              expenseColor: semantic.expense,
                              surfaceColor: semantic.card,
                              enterProgress: Curves.easeOutCubic.transform(
                                _enter.value,
                              ),
                              flowPhase: _flow.value,
                              flowing: _flow.isAnimating,
                            ),
                          ),
                        ),
                      ),
                      for (var i = 0; i < data.points.length; i++)
                        _monthButton(context, data, i, width),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 4),
        _summaryRow(context, point),
      ],
    );
  }

  Widget _legendDot(Color color, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
      const SizedBox(width: 5),
      Text(
        label.tr,
        style: TextStyle(
          fontSize: FontSizes.caption,
          fontWeight: FontWeight.w700,
          color: Theme.of(
            context,
          ).colorScheme.onSurface.withValues(alpha: 0.7),
        ),
      ),
    ],
  );

  Widget _monthButton(
    BuildContext context,
    MoneyRiverData data,
    int index,
    double width,
  ) {
    final count = data.points.length;
    final centerX = count == 1
        ? width / 2
        : width - (index / (count - 1)) * width;
    final buttonWidth = math.max(48.0, width / math.max(count, 1));
    final left = (centerX - buttonWidth / 2).clamp(0.0, width - buttonWidth);
    final selected = index == _selected;
    final monthName = Fmt.monthName(J.of(data.points[index].monthStart).month);
    final scheme = Theme.of(context).colorScheme;

    return Positioned(
      left: left,
      bottom: 0,
      width: buttonWidth,
      height: 48,
      child: Semantics(
        button: true,
        selected: selected,
        label: monthName,
        onTap: () => _select(index),
        child: InkWell(
          key: ValueKey('money_river_month_$index'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => _select(index),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: selected
                  ? BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(99),
                    )
                  : null,
              child: Text(
                monthName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: selected
                      ? SemanticColors.of(context).primary
                      : scheme.onSurface.withValues(alpha: 0.62),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _summaryRow(BuildContext context, MonthPoint point) {
    final semantic = SemanticColors.of(context);
    final netColor = point.profit >= 0 ? semantic.revenue : semantic.expense;
    return Row(
      children: [
        Expanded(
          child: _summaryValue(
            context,
            label: 'Income',
            value: Money.text(point.income, compact: true),
            color: semantic.revenue,
          ),
        ),
        Expanded(
          child: _summaryValue(
            context,
            label: 'Expense',
            value: Money.text(point.expense, compact: true),
            color: semantic.expense,
          ),
        ),
        Expanded(
          child: _summaryValue(
            context,
            label: 'Net',
            value: Money.text(point.profit, compact: true, signed: true),
            color: netColor,
          ),
        ),
      ],
    );
  }

  Widget _summaryValue(
    BuildContext context, {
    required String label,
    required String value,
    required Color color,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label.tr,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: FontSizes.caption,
            fontWeight: FontWeight.w600,
            color: onSurface.withValues(alpha: 0.58),
          ),
        ),
        const SizedBox(height: 1),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              fontSize: FontSizes.body,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _MoneyRiverPainter extends CustomPainter {
  const _MoneyRiverPainter({
    required this.data,
    required this.selectedIndex,
    required this.incomeColor,
    required this.expenseColor,
    required this.surfaceColor,
    required this.enterProgress,
    required this.flowPhase,
    required this.flowing,
  });

  final MoneyRiverData data;
  final int selectedIndex;
  final Color incomeColor;
  final Color expenseColor;
  final Color surfaceColor;
  final double enterProgress;
  final double flowPhase;
  final bool flowing;

  static const double _topPad = 14;
  static const double _bottomPad = 10;

  double _x(int index, Size size) {
    final count = data.points.length;
    if (count == 1) return size.width / 2;
    // RTL time flow: oldest at the right, current at the left.
    return size.width - (index / (count - 1)) * size.width;
  }

  double _y(double fraction, Size size) {
    final plotHeight = size.height - _topPad - _bottomPad;
    return _topPad + (1 - fraction.clamp(0.0, 1.0)) * plotHeight;
  }

  double _thickness(double fraction) => 3 + 9 * fraction.clamp(0.0, 1.0);

  /// Smooth (Catmull-Rom) sample of a per-month value at [position],
  /// where whole numbers are month nodes.
  double _sample(List<double> values, double position) {
    if (values.length == 1) return values.first;
    final clamped = position.clamp(0.0, values.length - 1.0);
    final i = clamped.floor().clamp(0, values.length - 2);
    final t = clamped - i;
    final p0 = values[math.max(0, i - 1)];
    final p1 = values[i];
    final p2 = values[i + 1];
    final p3 = values[math.min(values.length - 1, i + 2)];
    final t2 = t * t;
    final t3 = t2 * t;
    return 0.5 *
        ((2 * p1) +
            (-p0 + p2) * t +
            (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 +
            (-p0 + 3 * p1 - 3 * p2 + p3) * t3);
  }

  List<Offset> _curvePoints(
    Size size,
    List<double> fractions, {
    int samplesPerMonth = 18,
  }) {
    final count = data.points.length;
    if (count == 1) {
      final y = _y(fractions.first, size);
      return [
        Offset(size.width * 0.28, y),
        Offset(size.width / 2, y),
        Offset(size.width * 0.72, y),
      ];
    }
    final totalSamples = (count - 1) * samplesPerMonth;
    return [
      for (var s = 0; s <= totalSamples; s++)
        () {
          final position = s / samplesPerMonth;
          final x = size.width - (position / (count - 1)) * size.width;
          return Offset(x, _y(_sample(fractions, position), size));
        }(),
    ];
  }

  Path _ribbonPath(
    Size size,
    List<double> fractions,
  ) {
    final centers = _curvePoints(size, fractions);
    final count = data.points.length;
    final top = <Offset>[];
    final bottom = <Offset>[];
    for (var s = 0; s < centers.length; s++) {
      final position = count == 1
          ? 0.0
          : (s / (centers.length - 1)) * (count - 1);
      final half = _thickness(_sample(fractions, position)) / 2;
      top.add(Offset(centers[s].dx, centers[s].dy - half));
      bottom.add(Offset(centers[s].dx, centers[s].dy + half));
    }
    final path = Path()..moveTo(top.first.dx, top.first.dy);
    for (final point in top.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    for (final point in bottom.reversed) {
      path.lineTo(point.dx, point.dy);
    }
    return path..close();
  }

  Path _centerPath(List<Offset> points) {
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty || size.isEmpty) return;
    final incomeFractions = [
      for (var i = 0; i < data.points.length; i++) data.incomeFraction(i),
    ];
    final expenseFractions = [
      for (var i = 0; i < data.points.length; i++) data.expenseFraction(i),
    ];
    final incomeCenters = _curvePoints(size, incomeFractions);
    final expenseCenters = _curvePoints(size, expenseFractions);

    canvas.save();
    if (enterProgress < 1) {
      // Draw in with the time flow: reveal from the right (oldest)
      // toward the left (current month).
      final revealWidth = size.width * enterProgress.clamp(0.0, 1.0);
      canvas.clipRect(
        Rect.fromLTWH(size.width - revealWidth, 0, revealWidth, size.height),
      );
    }

    // Gap shade between the ribbons, split by sign so surplus and
    // deficit never share one misleading colour.
    if (data.points.length > 1) {
      final samples = incomeCenters.length;
      for (var s = 0; s + 1 < samples; s++) {
        final position = (s + 0.5) / (samples - 1) * (data.points.length - 1);
        final netFraction =
            _sample(incomeFractions, position) -
            _sample(expenseFractions, position);
        if (netFraction == 0) continue;
        final color = (netFraction > 0 ? incomeColor : expenseColor)
            .withValues(alpha: 0.16);
        final quad = Path()
          ..moveTo(incomeCenters[s].dx, incomeCenters[s].dy)
          ..lineTo(incomeCenters[s + 1].dx, incomeCenters[s + 1].dy)
          ..lineTo(expenseCenters[s + 1].dx, expenseCenters[s + 1].dy)
          ..lineTo(expenseCenters[s].dx, expenseCenters[s].dy)
          ..close();
        canvas.drawPath(quad, Paint()..color = color);
      }
    }

    canvas.drawPath(
      _ribbonPath(size, expenseFractions),
      Paint()..color = expenseColor.withValues(alpha: 0.30),
    );
    canvas.drawPath(
      _ribbonPath(size, incomeFractions),
      Paint()..color = incomeColor.withValues(alpha: 0.30),
    );
    canvas.drawPath(
      _centerPath(expenseCenters),
      Paint()
        ..color = expenseColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      _centerPath(incomeCenters),
      Paint()
        ..color = incomeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    if (flowing) {
      _drawFlowDots(canvas, incomeCenters, incomeColor, 0);
      _drawFlowDots(canvas, expenseCenters, expenseColor, 0.5);
    }

    // Month nodes; the selected month gets a ring on both ribbons.
    for (var i = 0; i < data.points.length; i++) {
      final x = _x(i, size);
      final selected = i == selectedIndex;
      for (final (fraction, color) in [
        (incomeFractions[i], incomeColor),
        (expenseFractions[i], expenseColor),
      ]) {
        final center = Offset(x, _y(fraction, size));
        if (selected) {
          canvas.drawCircle(
            center,
            8,
            Paint()..color = color.withValues(alpha: 0.22),
          );
        }
        canvas.drawCircle(center, selected ? 5 : 3.4, Paint()..color = color);
        canvas.drawCircle(
          center,
          selected ? 5 : 3.4,
          Paint()
            ..color = surfaceColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
      }
    }

    canvas.restore();
  }

  void _drawFlowDots(
    Canvas canvas,
    List<Offset> centers,
    Color color,
    double phaseOffset,
  ) {
    if (centers.length < 2) return;
    for (var dot = 0; dot < 3; dot++) {
      final phase = (flowPhase + phaseOffset + dot / 3) % 1.0;
      final position = phase * (centers.length - 1);
      final index = position.floor().clamp(0, centers.length - 2);
      final t = position - index;
      final point = Offset.lerp(centers[index], centers[index + 1], t)!;
      final fade = math.sin(phase * math.pi).clamp(0.0, 1.0);
      canvas.drawCircle(
        point,
        2.6,
        Paint()..color = color.withValues(alpha: 0.25 + 0.55 * fade),
      );
    }
  }

  @override
  bool shouldRepaint(_MoneyRiverPainter old) =>
      old.data.points != data.points ||
      old.selectedIndex != selectedIndex ||
      old.incomeColor != incomeColor ||
      old.expenseColor != expenseColor ||
      old.surfaceColor != surfaceColor ||
      old.enterProgress != enterProgress ||
      old.flowPhase != flowPhase ||
      old.flowing != flowing;
}
