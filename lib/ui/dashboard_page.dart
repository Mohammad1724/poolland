
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/format_utils.dart';
import '../core/haptics.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../core/platform_info.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'customer_detail_page.dart';
import 'design.dart';
import 'forms/budget_recurring_sheets.dart';
import 'forms/sell_subscription_page.dart';
import 'motion_kit.dart';
import 'sms_page.dart';
import 'widgets/date_picker.dart';
import 'widgets/widgets.dart';

enum _DashboardPeriod { thisMonth, today, thisWeek, thisYear, all, custom }

/// Unified home dashboard with Personal (`شخصی`) first and Business (`کسب‌وکار`)
/// second, connected by a 1:1 finger-tracking magnetic horizontal slider.
/// Each scope shows a small cash-profit row, a month-end forecast, and an
/// upcoming-events timeline — nothing else.
class DashboardPage extends StatefulWidget {
  const DashboardPage({
    super.key,
    required this.onNavigate,
    this.controller,
    this.initialScope = TxnScope.personal,
  });

  final void Function(int index) onNavigate;

  /// Owned by the shell, so tapping the already-open tab can scroll this page
  /// back to the top. Tests and other callers can leave it null.
  final ScrollController? controller;

  /// Defaults to [TxnScope.personal] so the Personal view is first, followed
  /// by Business.
  final TxnScope initialScope;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage>
    with SingleTickerProviderStateMixin {
  late TxnScope _scope;

  /// Continuous position controller: 0.0 = Personal (first tab),
  /// 1.0 = Business (second tab).
  late final AnimationController _pos;

  bool _isDragging = false;
  bool _gestureConsumed = false;
  double _startPos = 0.0;
  double _dragDx = 0.0;
  double _dragDir = 0.0;
  double _signedDir = 1.0;

  _DashboardPeriod _period = _DashboardPeriod.thisMonth;
  DateTime? _customFrom;
  DateTime? _customTo;

  (DateTime?, DateTime?) _dashboardBounds() {
    final now = DateTime.now();
    return switch (_period) {
      _DashboardPeriod.thisMonth => (J.startOfMonth(now), J.endOfMonth(now)),
      _DashboardPeriod.today => (J.startOfDay(now), J.endOfDay(now)),
      _DashboardPeriod.thisWeek => (
        J.startOfDay(J.addDays(now, -6)),
        J.endOfDay(now),
      ),
      _DashboardPeriod.thisYear => (J.startOfYear(now), J.endOfMonth(now)),
      _DashboardPeriod.all => (null, null),
      _DashboardPeriod.custom => (
        J.startOfDay(_customFrom ?? J.startOfMonth(now)),
        J.endOfDay(_customTo ?? now),
      ),
    };
  }

  String _periodLabel() => switch (_period) {
    _DashboardPeriod.thisMonth => 'This month'.tr,
    _DashboardPeriod.today => 'Today'.tr,
    _DashboardPeriod.thisWeek => 'This week'.tr,
    _DashboardPeriod.thisYear => 'This year'.tr,
    _DashboardPeriod.all => 'All transactions'.tr,
    _DashboardPeriod.custom => '{from} to {to}'.trArgs({
      'from': J.d(_customFrom ?? J.startOfMonth(DateTime.now())),
      'to': J.d(_customTo ?? DateTime.now()),
    }),
  };

  Future<void> _showDashboardPeriodSheet(BuildContext context) async {
    final options = <(_DashboardPeriod, String, IconData)>[
      (
        _DashboardPeriod.all,
        'All transactions'.tr,
        Icons.all_inclusive_rounded,
      ),
      (_DashboardPeriod.today, 'Today'.tr, Icons.today_rounded),
      (_DashboardPeriod.thisWeek, 'This week'.tr, Icons.date_range_rounded),
      (
        _DashboardPeriod.thisMonth,
        'This month'.tr,
        Icons.calendar_month_rounded,
      ),
      (
        _DashboardPeriod.thisYear,
        'This year'.tr,
        Icons.calendar_view_month_rounded,
      ),
      (
        _DashboardPeriod.custom,
        'Select date range'.tr,
        Icons.edit_calendar_rounded,
      ),
    ];

    final picked = await showLedgerSheet<_DashboardPeriod>(
      context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        // Material (not a decorated Container) so the ListTiles below
        // paint their ink on it instead of under a DecoratedBox.
        return Material(
          color: Theme.of(ctx).cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetHandle(),
                const SizedBox(height: 10),
                for (final (period, label, icon) in options)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    leading: Icon(
                      icon,
                      size: 20,
                      color: _period == period
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.65),
                    ),
                    title: Text(
                      label,
                      style: TextStyle(
                        fontSize: FontSizes.body,
                        fontWeight: _period == period
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: _period == period
                            ? scheme.primary
                            : scheme.onSurface,
                      ),
                    ),
                    trailing: _period == period
                        ? Icon(
                            Icons.check_circle_rounded,
                            size: 19,
                            color: scheme.primary,
                          )
                        : null,
                    onTap: () => Navigator.pop(ctx, period),
                  ),
              ],
            ),
          ),
        );
      },
    );

    if (picked == null || !mounted) return;
    if (picked == _DashboardPeriod.custom) {
      await _pickCustomDashboardRange();
    } else {
      setState(() => _period = picked);
    }
  }

  Future<void> _pickCustomDashboardRange() async {
    var tempFrom = _customFrom ?? J.startOfMonth(DateTime.now());
    var tempTo = _customTo ?? DateTime.now();

    final applied = await showLedgerSheet<bool>(
      context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final scheme = Theme.of(ctx).colorScheme;
            return Container(
              decoration: BoxDecoration(
                color: Theme.of(ctx).cardColor,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SheetHandle(),
                  const SizedBox(height: 12),
                  Text(
                    'Select date range'.tr,
                    style: const TextStyle(
                      fontSize: FontSizes.title,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () async {
                            final d = await showJalaliPicker(
                              ctx,
                              initial: tempFrom,
                            );
                            if (d != null) {
                              setSheetState(() => tempFrom = d);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: scheme.primary.withValues(alpha: 0.22),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'From date'.tr,
                                  style: TextStyle(
                                    fontSize: FontSizes.caption,
                                    color: scheme.onSurface.withValues(
                                      alpha: 0.62,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  J.d(tempFrom),
                                  style: const TextStyle(
                                    fontSize: FontSizes.body,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () async {
                            final d = await showJalaliPicker(
                              ctx,
                              initial: tempTo,
                            );
                            if (d != null) {
                              setSheetState(() => tempTo = d);
                            }
                          },
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: scheme.primary.withValues(alpha: 0.22),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'To date'.tr,
                                  style: TextStyle(
                                    fontSize: FontSizes.caption,
                                    color: scheme.onSurface.withValues(
                                      alpha: 0.62,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  J.d(tempTo),
                                  style: const TextStyle(
                                    fontSize: FontSizes.body,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text('Apply'.tr),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (applied == true && mounted) {
      setState(() {
        if (tempTo.isBefore(tempFrom)) {
          _customFrom = tempTo;
          _customTo = tempFrom;
        } else {
          _customFrom = tempFrom;
          _customTo = tempTo;
        }
        _period = _DashboardPeriod.custom;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _scope = widget.initialScope;
    _startPos = _scope == TxnScope.business ? 1.0 : 0.0;
    _pos = AnimationController(
      vsync: this,
      value: _startPos,
      duration: const Duration(milliseconds: 240),
    );
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  /// Continuous 0.0 (Personal, first tab) -> 1.0 (Business, second tab)
  /// progress for the top segmented pill indicator.
  double get _businessProgress => _pos.value.clamp(0.0, 1.0);

  void _changeScopeByTap(AppRepository repo, TxnScope target) {
    final targetPos = target == TxnScope.business ? 1.0 : 0.0;
    if (_scope == target && (_pos.value - targetPos).abs() < 0.001) return;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final dirForTarget = target == TxnScope.business
        ? (isRtl ? 1.0 : -1.0)
        : (isRtl ? -1.0 : 1.0);
    _signedDir = target == TxnScope.business ? dirForTarget : -dirForTarget;
    _isDragging = false;
    _gestureConsumed = true;
    _scope = target;
    Haptics.selection();
    if (Motion.on(context)) {
      _pos.animateTo(
        targetPos,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    } else {
      _pos.value = targetPos;
    }
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_pos.isAnimating) {
      _pos.stop();
    }
    _scope = _pos.value >= 0.5 ? TxnScope.business : TxnScope.personal;
    _startPos = _scope == TxnScope.business ? 1.0 : 0.0;
    _pos.value = _startPos;
    _dragDx = 0.0;
    _dragDir = 0.0;
    _isDragging = true;
    _gestureConsumed = false;
  }

  void _handleHorizontalDragUpdate(
    AppRepository repo,
    DragUpdateDetails details,
  ) {
    if (_gestureConsumed || !_isDragging) return;
    final width = (context.size?.width ?? 360.0).clamp(240.0, 700.0);
    _dragDx += details.delta.dx;
    if (_dragDir == 0.0) {
      if (_dragDx.abs() < 8.0) {
        _pos.value = _startPos;
        return;
      }
      _dragDir = _dragDx.sign;
      _signedDir = _startPos < 0.5 ? _dragDir : -_dragDir;
    }

    final progress = ((_dragDx * _dragDir) - 8.0).clamp(0.0, width);
    final fraction = (progress / width).clamp(0.0, 1.0);

    // Require dragging ~45% of the screen before the mid-drag magnet
    // automatically pulls the page to the end and locks out the rest of the
    // finger hold.
    if (fraction >= 0.45) {
      _triggerMagneticSnap(toBusiness: _startPos < 0.5, fromFraction: fraction);
    } else {
      _pos.value = _startPos < 0.5 ? fraction : (1.0 - fraction);
    }
  }

  void _triggerMagneticSnap({
    required bool toBusiness,
    required double fromFraction,
  }) {
    _gestureConsumed = true;
    _isDragging = false;
    final target = toBusiness ? TxnScope.business : TxnScope.personal;
    final targetPos = toBusiness ? 1.0 : 0.0;
    _scope = target;
    Haptics.selection();
    final remaining = (1.0 - fromFraction).clamp(0.15, 1.0);
    final durationMs = (230 * remaining).round().clamp(110, 230);
    _pos.animateTo(
      targetPos,
      duration: Duration(milliseconds: durationMs),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleHorizontalDragEnd(AppRepository repo, DragEndDetails details) {
    if (_gestureConsumed || !_isDragging) {
      _isDragging = false;
      return;
    }
    _isDragging = false;
    _gestureConsumed = true;
    final width = (context.size?.width ?? 360.0).clamp(240.0, 700.0);
    final velocity = details.primaryVelocity ?? 0.0;
    final dir = _dragDir != 0.0
        ? _dragDir
        : (velocity.abs() > 1.0 ? velocity.sign : 0.0);
    if (dir == 0.0) {
      _pos.value = _startPos;
      return;
    }
    _signedDir = _startPos < 0.5 ? dir : -dir;
    final progress = _dragDir != 0.0
        ? ((_dragDx * _dragDir) - 8.0).clamp(0.0, width)
        : 0.0;
    final fraction = (progress / width).clamp(0.0, 1.0);
    final flingInSameDir = (velocity * dir) > 240;
    final shouldSnapToTarget = progress >= width * 0.30 || flingInSameDir;

    if (shouldSnapToTarget) {
      _triggerMagneticSnap(toBusiness: _startPos < 0.5, fromFraction: fraction);
    } else {
      _pos.animateTo(
        _startPos,
        duration: const Duration(milliseconds: 170),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _handleHorizontalDragCancel() {
    if (_gestureConsumed || !_isDragging) {
      _isDragging = false;
      return;
    }
    _isDragging = false;
    _gestureConsumed = true;
    _pos.animateTo(
      _startPos,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    return Stack(
      children: [
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 240,
          child: AmbientAurora(),
        ),
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _handleHorizontalDragStart,
          onHorizontalDragUpdate: (d) => _handleHorizontalDragUpdate(repo, d),
          onHorizontalDragCancel: _handleHorizontalDragCancel,
          onHorizontalDragEnd: (d) => _handleHorizontalDragEnd(repo, d),
          child: RefreshIndicator(
            onRefresh: () => repo.refreshAll(),
            color: Theme.of(context).colorScheme.primary,
            child: ListView(
              controller: widget.controller,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 100),
              children: [
                // -------- Month header --------
                _topHeader(context, repo),
                const SizedBox(height: 12),

                // -------- Magnetic Scope Switcher (Personal first, Business second)
                _scopeSwitchBar(repo),
                const SizedBox(height: 12),

                // -------- Magnetic 2-Page Scope Content --------
                _buildMagneticScopeBody(context, repo),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _topHeader(BuildContext context, AppRepository repo) {
    return Wrap(
      spacing: Insets.sm,
      runSpacing: Insets.sm,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: MediaQuery.sizeOf(context).width < 360
              ? double.infinity
              : null,
          // Month only: a greeting carries no information and just
          // pushes the hero number down.
          child: Text(
            J.mLabel(DateTime.now()),
            style: const TextStyle(
              fontSize: FontSizes.title,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        // Only the business side carries a header chip: the active
        // subscription count is new information, while a «Personal» chip
        // merely repeated the scope switcher directly below.
        AnimatedBuilder(
          animation: _pos,
          builder: (context, _) {
            if (_pos.value < 0.5) return const SizedBox.shrink();
            return TagChip(
              '{count} active subscriptions'.trArgs({
                'count': repo.activeSubsCount,
              }),
              color: SemanticColors.of(context).revenue,
              icon: Icons.check_circle_rounded,
            );
          },
        ),
      ],
    );
  }

  /// Segmented bar with «شخصی» (`Personal`) first and «کسب‌وکار» (`Business`)
  /// second, whose active pill glides continuously with finger drag and snaps
  /// magnetically into place.
  Widget _scopeSwitchBar(AppRepository repo) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _pos,
      builder: (context, _) {
        final p = _businessProgress;
        final alignX = -1.0 + 2.0 * p;

        return Container(
          height: 55,
          padding: const EdgeInsets.all(3.5),
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.055),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.onSurface.withValues(alpha: 0.08)),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Align(
                  alignment: AlignmentDirectional(alignX, 0),
                  child: FractionallySizedBox(
                    widthFactor: 0.5,
                    heightFactor: 1.0,
                    child: Container(
                      decoration: BoxDecoration(
                        color: Theme.of(context).cardColor,
                        borderRadius: BorderRadius.circular(10.5),
                        border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.42),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: _DashboardScopeTab(
                      label: 'Personal'.tr,
                      icon: Icons.person_outline_rounded,
                      selected: p < 0.5,
                      onTap: () => _changeScopeByTap(repo, TxnScope.personal),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: _DashboardScopeTab(
                      label: 'Business'.tr,
                      icon: Icons.business_center_outlined,
                      selected: p >= 0.5,
                      onTap: () => _changeScopeByTap(repo, TxnScope.business),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMagneticScopeBody(BuildContext context, AppRepository repo) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width - 32;

        // Pre-build and keep both scope pages mounted inside RepaintBoundaries
        // and Offstage so finger dragging and magnetic snapping translate GPU
        // layers at 60–120 FPS with zero widget tree teardown or rebuilds.
        final personalChild = RepaintBoundary(
          child: _buildScopeContent(context, repo, TxnScope.personal),
        );
        final businessChild = RepaintBoundary(
          child: _buildScopeContent(context, repo, TxnScope.business),
        );

        return ClipRect(
          child: AnimatedBuilder(
            animation: _pos,
            builder: (context, _) {
              final p = _pos.value.clamp(0.0, 1.0);
              final isPurePersonal = p <= 0.001;
              final isPureBusiness = p >= 0.999;
              final isMoving = !isPurePersonal && !isPureBusiness;
              final tab0Dx = isPurePersonal ? 0.0 : _signedDir * width * p;
              final tab1Dx = isPureBusiness
                  ? 0.0
                  : _signedDir * width * (p - 1.0);

              return Stack(
                alignment: Alignment.topCenter,
                children: [
                  Offstage(
                    offstage: isPureBusiness,
                    child: IgnorePointer(
                      ignoring: isMoving || isPureBusiness,
                      child: Transform.translate(
                        offset: Offset(tab0Dx, 0),
                        child: personalChild,
                      ),
                    ),
                  ),
                  Offstage(
                    offstage: isPurePersonal,
                    child: IgnorePointer(
                      ignoring: isMoving || isPurePersonal,
                      child: Transform.translate(
                        offset: Offset(tab1Dx, 0),
                        child: businessChild,
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildScopeContent(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _buildScopeChildren(context, repo, pageScope),
    );
  }

  /// Dashboard = small cash profit, month-end forecast, upcoming
  /// timeline. Recent transactions live in the Transactions tab, the
  /// category breakdown and 6-month trend in Reports — repeating them
  /// here only made the page long.
  List<Widget> _buildScopeChildren(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    final (rangeFrom, rangeTo) = _dashboardBounds();
    final summary = repo.summary(
      from: rangeFrom,
      to: rangeTo,
      scope: pageScope,
    );
    final now = DateTime.now();
    final forecast = Ledger.forecastMonth(
      repo.summary(from: J.startOfMonth(now), to: now, scope: pageScope),
      now: now,
    );
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final compactLayout = MediaQuery.sizeOf(context).width < 360;

    return <Widget>[
      _smallProfitCard(
        context: context,
        summary: summary,
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      const SizedBox(height: 12),
      _forecastCard(
        context: context,
        forecast: forecast,
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      const SizedBox(height: 6),
      SectionTitle('Upcoming', icon: Icons.timeline_rounded),
      _timelineCard(context, repo, pageScope, onSurface),
    ];
  }

  /// Cash profit for the selected period, deliberately small: the
  /// forecast below is the headline now, this row is the fact it is
  /// extrapolated from.
  Widget _smallProfitCard({
    required BuildContext context,
    required Summary summary,
    required Color onSurface,
    required bool compactLayout,
  }) {
    final profitColor = summary.profit >= 0
        ? SemanticColors.of(context).revenue
        : SemanticColors.of(context).expense;
    return CardBox(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Cash profit'.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.7),
                  ),
                ),
              ),
              InkWell(
                onTap: () => _showDashboardPeriodSheet(context),
                borderRadius: BorderRadius.circular(10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: Taps.minHeight),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.calendar_month_rounded,
                        size: 16,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _periodLabel(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: onSurface.withValues(alpha: 0.78),
                        ),
                      ),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: onSurface.withValues(alpha: 0.65),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: CopyMoney(
              value: summary.profit,
              child: OdometerMoney(
                summary.profit,
                compact: compactLayout,
                signed: true,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: FontSizes.headline,
                  fontWeight: FontWeight.w800,
                  color: profitColor,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          // Income/expense on their own rows, never ellipsised: squeezed
          // beside the profit figure they truncated («هزینه‌های
          // پرداخت‌شده…») on a real phone.
          _profitDetailRow(
            context,
            'Income received',
            summary.income,
            SemanticColors.of(context).revenue,
            onSurface,
          ),
          _profitDetailRow(
            context,
            'Expenses paid',
            summary.expensePaid,
            SemanticColors.of(context).expense,
            onSurface,
          ),
        ],
      ),
    );
  }

  Widget _profitDetailRow(
    BuildContext context,
    String label,
    double amount,
    Color amountColor,
    Color onSurface,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label.tr,
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: onSurface.withValues(alpha: 0.65),
              ),
            ),
          ),
          MoneyText(
            amount,
            compact: true,
            style: TextStyle(
              fontSize: FontSizes.caption,
              fontWeight: FontWeight.w700,
              color: amountColor,
            ),
          ),
        ],
      ),
    );
  }

  /// Month-end forecast at the current daily pace, labelled as a
  /// forecast with its basis (elapsed days) so it never reads as a
  /// recorded fact.
  Widget _forecastCard({
    required BuildContext context,
    required MonthForecast forecast,
    required Color onSurface,
    required bool compactLayout,
  }) {
    final projected = forecast.projectedProfit;
    final color = projected >= 0
        ? SemanticColors.of(context).revenue
        : SemanticColors.of(context).expense;
    return CardBox(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.insights_rounded, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Month-end forecast'.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                '{elapsed} of {total} days'.trArgs({
                  'elapsed': forecast.elapsedDays,
                  'total': forecast.totalDays,
                }),
                style: TextStyle(
                    fontSize: FontSizes.caption,
                  color: onSurface.withValues(alpha: 0.65),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'If this pace continues'.tr,
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: onSurface.withValues(alpha: 0.65),
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: CopyMoney(
              value: projected,
              child: OdometerMoney(
                projected,
                compact: compactLayout,
                signed: true,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: FontSizes.display,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // Elapsed days fill from the start edge (right in RTL), the
          // remaining days stay as the track on the end side — explicit
          // directional alignment so it matches every other bar and
          // never depends on the indicator's own direction handling.
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: Container(
              height: 6,
              color: onSurface.withValues(alpha: 0.08),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  key: const ValueKey('forecast_progress_fill'),
                  widthFactor: forecast.progress.clamp(0.0, 1.0),
                  heightFactor: 1,
                  child: ColoredBox(color: color),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _miniStat(
                  context,
                  'Projected income',
                  forecast.projectedIncome,
                  SemanticColors.of(context).revenue,
                  Icons.trending_up_rounded,
                ),
              ),
              Container(
                width: 1,
                height: 36,
                color: Theme.of(context).dividerColor,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _miniStat(
                  context,
                  'Projected expenses',
                  forecast.projectedExpense,
                  SemanticColors.of(context).expense,
                  Icons.trending_down_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Based on the first {days} days of the month'.trArgs({
              'days': forecast.elapsedDays,
            }),
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: onSurface.withValues(alpha: 0.55),
            ),
          ),
        ],
      ),
    );
  }

  /// Upcoming events for the scope, soonest first, capped at five so
  /// the dashboard stays one glance. Business: bank SMS awaiting
  /// review, subscriptions expiring soon or expired, receivables, and
  /// recurring rules. Personal: recurring rules (rent, installments)
  /// and budgets near or over their limit.
  List<_TimelineEvent> _timelineEvents(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    final now = DateTime.now();
    final events = <_TimelineEvent>[];
    final semantic = SemanticColors.of(context);

    if (pageScope == TxnScope.business) {
      if (isAndroidPlatform && repo.smsPendingCount > 0) {
        events.add(
          _TimelineEvent(
            date: now,
            icon: Icons.sms_rounded,
            color: semantic.warning,
            title: 'Bank SMS'.tr,
            subtitle: '{count} transactions awaiting review'.trArgs({
              'count': repo.smsPendingCount,
            }),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SmsPage()),
            ),
          ),
        );
      }
      for (final sub in repo.alerts) {
        final customer = repo.customerById(sub.customerId);
        final days = Ledger.daysLeft(sub, now: now);
        events.add(
          _TimelineEvent(
            date: sub.endDate,
            icon: Icons.event_busy_rounded,
            color: Ledger.subStatus(
              sub,
              now: now,
              reminderDays: repo.settings.reminderDays,
            ).colorIn(semantic),
            title: customer?.name ?? 'No customer'.tr,
            subtitle:
                '${sub.planName.tr} • ${Fmt.expiryLabel(days)} • ${J.d(sub.endDate)}',
            onTap: customer == null
                ? () => widget.onNavigate(2)
                : () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CustomerDetailPage(customer: customer),
                    ),
                  ),
            trailing: IconButton(
              tooltip: 'Renew'.tr,
              style: IconButton.styleFrom(
                minimumSize: const Size(Taps.icon, Taps.icon),
              ),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SellSubscriptionPage(renewFrom: sub),
                ),
              ),
              icon: const Icon(Icons.autorenew_rounded, size: 19),
            ),
          ),
        );
      }
      final totals = repo.totals;
      if (totals.receivable > 0.5) {
        events.add(
          _TimelineEvent(
            date: now,
            icon: Icons.account_balance_wallet_outlined,
            color: semantic.receivable,
            title: 'Business receivables'.tr,
            subtitle:
                '${Money.text(totals.receivable, compact: true)} • '
                '${'{count} debtors'.trArgs({'count': totals.debtorsCount})}',
            onTap: () => widget.onNavigate(1),
          ),
        );
      }
    } else {
      for (final usage in repo.budgetUsages(now: now)) {
        if (usage.ratio < 0.8) continue;
        events.add(
          _TimelineEvent(
            date: J.endOfMonth(now),
            icon: Icons.pie_chart_outline_rounded,
            color: usage.isOver ? semantic.expense : semantic.warning,
            title: usage.categoryName.tr,
            subtitle:
                '${(usage.isOver ? 'Budget over its limit' : 'Budget near its limit').tr}'
                ' • ${Fmt.percent(usage.ratio)}'
                ' • ${Money.text(usage.spent, compact: true)} / ${Money.text(usage.budget.limit, compact: true)}',
            onTap: () => showLedgerSheet<void>(
              context,
              builder: (_) => BudgetEditSheet(initial: usage.budget),
            ),
          ),
        );
      }
    }

    for (final rule in repo.recurringRules) {
      if (!rule.enabled || rule.scope != pageScope) continue;
      final due = rule.nextDue(now);
      if (due == null) continue;
      events.add(
        _TimelineEvent(
          date: due,
          icon: Icons.autorenew_rounded,
          color: rule.kind == TxnKind.income
              ? semantic.revenue
              : semantic.expense,
          title: rule.title,
          subtitle:
              '${rule.period.label} • ${Money.text(rule.amount, currency: rule.currency)}'
              ' • ${Fmt.expiryLabel(J.daysBetween(now, due))} • ${J.d(due)}',
          onTap: () => showLedgerSheet<void>(
            context,
            builder: (_) => RecurringEditSheet(initial: rule),
          ),
        ),
      );
    }

    events.sort((a, b) => a.date.compareTo(b.date));
    return events.take(5).toList();
  }

  Widget _timelineCard(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
    Color onSurface,
  ) {
    final events = _timelineEvents(context, repo, pageScope);
    if (events.isEmpty) {
      // One compact row: an empty timeline is good news, not a card
      // that needs two lines and tall padding to say so.
      return CardBox(
        key: const ValueKey('timeline_empty'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.check_circle_outline_rounded,
              size: 18,
              color: SemanticColors.of(context).revenue,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'No upcoming events'.tr,
                style: const TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Flexible(
              child: Text(
                'Nothing needs your attention right now.'.tr,
                textAlign: TextAlign.end,
                style: TextStyle(
                fontSize: FontSizes.caption,
                  color: onSurface.withValues(alpha: 0.6),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            for (var i = 0; i < events.length; i++)
              _timelineRow(
                context,
                events[i],
                isLast: i == events.length - 1,
                onSurface: onSurface,
              ),
          ],
        ),
      ),
    );
  }

  Widget _timelineRow(
    BuildContext context,
    _TimelineEvent event, {
    required bool isLast,
    required Color onSurface,
  }) {
    return InkWell(
      onTap: event.onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 28,
                  child: Column(
                    children: [
                      const SizedBox(height: 14),
                      Container(
                        width: 28,
                        height: 28,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: event.color.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(event.icon, size: 15, color: event.color),
                      ),
                      if (!isLast)
                        Expanded(
                          child: Container(
                            width: 2,
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            color: onSurface.withValues(alpha: 0.10),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          event.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          event.subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: onSurface.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (event.trailing != null) ...[
                  const SizedBox(width: 4),
                  Center(child: event.trailing),
                ] else
                  Center(
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: onSurface.withValues(alpha: 0.45),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _miniStat(
    BuildContext context,
    String label,
    double value,
    Color color,
    IconData icon,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                label.tr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: onSurface.withValues(alpha: 0.65),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        CopyMoney(
          value: value,
          child: OdometerMoney(
            value,
            compact: MediaQuery.sizeOf(context).width < 360,
            style: TextStyle(
              fontSize: FontSizes.body,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

/// One upcoming event on the dashboard timeline, built only from real
/// repository data (alerts, receivables, SMS queue, recurring rules,
/// budget usage) — never placeholder entries.
class _TimelineEvent {
  const _TimelineEvent({
    required this.date,
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.trailing,
  });

  final DateTime date;
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? trailing;
}

class _DashboardScopeTab extends StatelessWidget {
  const _DashboardScopeTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final onSurface = scheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected
                    ? scheme.primary
                    : onSurface.withValues(alpha: 0.6),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                    color: selected
                        ? scheme.primary
                        : onSurface.withValues(alpha: 0.72),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
