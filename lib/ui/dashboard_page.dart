
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:provider/provider.dart';

import '../core/format_utils.dart';
import '../core/haptics.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../core/platform_info.dart';
import '../core/sms/sms_models.dart';
import '../data/dashboard_layout.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'customer_detail_page.dart';
import 'design.dart';
import 'forms/budget_recurring_sheets.dart';
import 'forms/sell_subscription_page.dart';
import 'forms/transaction_edit_page.dart';
import 'motion_kit.dart';
import 'sms_page.dart';
import 'widgets/category_donut_chart.dart';
import 'widgets/date_picker.dart';
import 'widgets/txn_actions.dart';
import 'widgets/widgets.dart';

enum _DashboardPeriod { thisMonth, today, thisWeek, thisYear, all, custom }

/// Unified home dashboard with Personal (`شخصی`) first and Business (`کسب‌وکار`)
/// second, connected by a 1:1 finger-tracking magnetic horizontal slider.
/// Sections are user-arrangeable per scope (show/hide + reorder, saved in
/// settings). The default is the exact dashboard Mohammadreza specified
/// on 2026-12-15: personal = income/expense chart, unregistered bank-SMS
/// transactions (collapsible), 10 recent transactions (collapsible);
/// business = income/expense chart and the customer counts card.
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

  /// Bumped on every [build]; a cached scope page built in an older
  /// generation is stale for the visible scope.
  int _buildGeneration = 0;

  /// The last scope page built for each scope, with its generation.
  /// The hidden scope keeps its last instance (so its state survives
  /// and Flutter skips rebuilding an identical widget) until a drag
  /// or snap brings it into view.
  final Map<TxnScope, (int, Widget)> _scopePages = {};

  /// Customer counts, memoised on the lists they read: the repository
  /// replaces these lists on every change, so identity is the key.
  CustomerStats? _customerStats;
  List<Customer>? _customerStatsCustomers;
  List<Subscription>? _customerStatsSubs;
  int? _customerStatsReminderDays;
  int? _customerStatsMinute;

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
          borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
                          ? SemanticColors.of(context).primary
                          : SemanticColors.of(context).muted,
                    ),
                    title: Text(
                      label,
                      style: TextStyle(
                        fontSize: FontSizes.body,
                        fontWeight: _period == period
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: _period == period
                            ? SemanticColors.of(context).primary
                            : scheme.onSurface,
                      ),
                    ),
                    trailing: _period == period
                        ? Icon(
                            Icons.check_circle_rounded,
                            size: 19,
                            color: SemanticColors.of(context).primary,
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
                  top: Radius.circular(Radii.sheet),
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
                      fontWeight: FontWeight.w700,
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
    _buildGeneration++;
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
            color: SemanticColors.of(context).primary,
            child: ListView(
              controller: widget.controller,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, Insets.listBottom),
              children: [
                // -------- Month header --------
                _topHeader(context, repo),
                const SizedBox(height: 2),

                // -------- Magnetic Scope Switcher (Personal first, Business second)
                _scopeSwitchBar(repo),
                const SizedBox(height: 8),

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
    return Row(
      children: [
        Expanded(
          // Month only: a greeting carries no information and just
          // pushes the chart down.
          child: Text(
            J.mLabel(DateTime.now()),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: FontSizes.title,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        TextButton.icon(
          key: const ValueKey('dashboard_layout_edit'),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, Taps.minHeight),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            tapTargetSize: MaterialTapTargetSize.padded,
          ),
          onPressed: () => _showLayoutEditor(context, repo),
          icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
          label: Text('Customize'.tr),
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
          // 56 - 2*4 padding = a full 48dp tab hit area.
          height: 56,
          padding: const EdgeInsets.all(4),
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

        // Only the visible scope is built while the switcher rests; the
        // other one is built once a drag or snap brings it into view and
        // then reused for every animation frame of that generation, so
        // dragging still only translates layers.
        return ClipRect(
          child: AnimatedBuilder(
            animation: _pos,
            builder: (context, _) {
              final p = _pos.value.clamp(0.0, 1.0);
              final isPurePersonal = p <= 0.001;
              final isPureBusiness = p >= 0.999;
              final isMoving = !isPurePersonal && !isPureBusiness;
              final personalChild = _scopePage(
                context,
                repo,
                TxnScope.personal,
                visible: !isPureBusiness,
              );
              final businessChild = _scopePage(
                context,
                repo,
                TxnScope.business,
                visible: !isPurePersonal,
              );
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

  /// The scope page for [scope]: rebuilt once per [build] while
  /// [visible]; while hidden, the last built instance (or nothing, if it
  /// was never shown) so its sections are neither recomputed nor laid out
  /// again.
  Widget _scopePage(
    BuildContext context,
    AppRepository repo,
    TxnScope scope, {
    required bool visible,
  }) {
    final cached = _scopePages[scope];
    if (cached != null && (!visible || cached.$1 == _buildGeneration)) {
      return cached.$2;
    }
    if (!visible) return const SizedBox.shrink();
    final page = RepaintBoundary(
      key: ValueKey('dashboard_scope_${scope.name}'),
      child: _buildScopeContent(context, repo, scope),
    );
    _scopePages[scope] = (_buildGeneration, page);
    return page;
  }

  CustomerStats _customerStatsFor(AppRepository repo) {
    final minute = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    final reminderDays = repo.settings.reminderDays;
    final cached = _customerStats;
    if (cached != null &&
        identical(_customerStatsCustomers, repo.customers) &&
        identical(_customerStatsSubs, repo.subscriptions) &&
        _customerStatsReminderDays == reminderDays &&
        _customerStatsMinute == minute) {
      return cached;
    }
    _customerStatsCustomers = repo.customers;
    _customerStatsSubs = repo.subscriptions;
    _customerStatsReminderDays = reminderDays;
    _customerStatsMinute = minute;
    return _customerStats = Ledger.customerStats(
      repo.customers,
      repo.subscriptions,
      reminderDays: reminderDays,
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

  DashboardLayout _layoutFor(AppRepository repo, TxnScope scope) =>
      DashboardLayout.parse(
        scope == TxnScope.personal
            ? repo.settings.dashboardLayoutPersonal
            : repo.settings.dashboardLayoutBusiness,
        scope,
      );

  Future<void> _saveLayout(
    AppRepository repo,
    TxnScope scope,
    DashboardLayout layout,
  ) => repo.updateSettings(
    scope == TxnScope.personal
        ? repo.settings.copyWith(dashboardLayoutPersonal: layout.encode())
        : repo.settings.copyWith(dashboardLayoutBusiness: layout.encode()),
  );

  String _sectionLabel(DashboardSection section) => switch (section) {
    DashboardSection.profit => 'Cash profit'.tr,
    DashboardSection.forecast => 'Month-end forecast'.tr,
    DashboardSection.upcoming => 'Upcoming'.tr,
    DashboardSection.breakdown => 'Category breakdown'.tr,
    DashboardSection.budgets => 'Monthly budgets'.tr,
    DashboardSection.trend => 'Income and expense chart'.tr,
    DashboardSection.recent => '10 recent transactions'.tr,
    DashboardSection.receivables => 'Receivables and payables'.tr,
    DashboardSection.cash => 'Business cash balance (today)'.tr,
    DashboardSection.pending => 'Bank SMS'.tr,
    DashboardSection.customers => 'Customers'.tr,
  };

  IconData _sectionIcon(DashboardSection section) => switch (section) {
    DashboardSection.profit => Icons.payments_outlined,
    DashboardSection.forecast => Icons.insights_rounded,
    DashboardSection.upcoming => Icons.timeline_rounded,
    DashboardSection.breakdown => Icons.pie_chart_outline_rounded,
    DashboardSection.budgets => Icons.pie_chart_outline_rounded,
    DashboardSection.trend => Icons.donut_large_rounded,
    DashboardSection.recent => Icons.receipt_long_outlined,
    DashboardSection.receivables => Icons.account_balance_wallet_outlined,
    DashboardSection.cash => Icons.wallet_outlined,
    DashboardSection.pending => Icons.sms_outlined,
    DashboardSection.customers => Icons.people_outline_rounded,
  };

  /// Customize mode for the current scope: every section with a show/hide
  /// switch, drag handle, and up/down buttons (the accessible path —
  /// drag alone is not reachable with TalkBack). Every change saves
  /// immediately, so closing the sheet never loses an arrangement.
  Future<void> _showLayoutEditor(
    BuildContext context,
    AppRepository repo,
  ) async {
    final scope = _scope;
    await showLedgerSheet<void>(
      context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final layout = _layoutFor(repo, scope);
            Future<void> apply(DashboardLayout next) async {
              await _saveLayout(repo, scope, next);
              if (ctx.mounted) setSheetState(() {});
            }

            return Material(
              color: Theme.of(ctx).cardColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(Radii.sheet),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SheetHandle(),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Customize dashboard'.tr,
                            style: const TextStyle(
                              fontSize: FontSizes.title,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('dashboard_layout_reset'),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, Taps.minHeight),
                          ),
                          onPressed: () =>
                              apply(DashboardLayout.defaults(scope)),
                          child: Text('Reset to default'.tr),
                        ),
                      ],
                    ),
                    Text(
                      scope == TxnScope.personal
                          ? 'Personal'.tr
                          : 'Business'.tr,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        color: SemanticColors.of(ctx).muted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 430),
                      child: ReorderableListView.builder(
                        shrinkWrap: true,
                        buildDefaultDragHandles: false,
                        itemCount: layout.order.length,
                        // onReorderItem already reports the final index;
                        // movedTo maps it back to moved()'s slot index.
                        onReorderItem: (oldIndex, newIndex) =>
                            apply(layout.movedTo(oldIndex, newIndex)),
                        itemBuilder: (ctx, index) {
                          final section = layout.order[index];
                          final shown = layout.visible.contains(section);
                          // Drag handle + label + switch only. The old
                          // visible up/down chevrons wasted width and
                          // truncated «تراکنش‌های ثبت‌نشده» on his phone;
                          // TalkBack reorders through the custom actions
                          // on the handle instead.
                          return SizedBox(
                            key: ValueKey('layout_row_${section.id}'),
                            height: 52,
                            child: Row(
                              children: [
                                ReorderableDragStartListener(
                                  index: index,
                                  child: Semantics(
                                    container: true,
                                    label:
                                        '${_sectionLabel(section)} — ${'Drag to reorder'.tr}',
                                    customSemanticsActions: {
                                      if (index > 0)
                                        CustomSemanticsAction(
                                          label: 'Move up'.tr,
                                        ): () => apply(
                                          layout.shifted(section, -1),
                                        ),
                                      if (index < layout.order.length - 1)
                                        CustomSemanticsAction(
                                          label: 'Move down'.tr,
                                        ): () => apply(
                                          layout.shifted(section, 1),
                                        ),
                                    },
                                    child: const SizedBox(
                                      width: 40,
                                      height: Taps.minHeight,
                                      child: Icon(
                                        Icons.drag_handle_rounded,
                                        size: 18,
                                      ),
                                    ),
                                  ),
                                ),
                                Icon(_sectionIcon(section), size: 17),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _sectionLabel(section),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: FontSizes.body,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () =>
                                      apply(layout.toggled(section, !shown)),
                                  child: SizedBox(
                                    width: 52,
                                    height: Taps.minHeight,
                                    child: Center(
                                    child: Transform.scale(
                                      scale: 0.82,
                                      child: Switch(
                                        key: ValueKey(
                                          'layout_switch_${section.id}',
                                        ),
                                        value: shown,
                                        onChanged: (value) => apply(
                                          layout.toggled(section, value),
                                        ),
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
          },
        );
      },
    );
  }

  List<Widget> _buildScopeChildren(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    final layout = _layoutFor(repo, pageScope);
    final children = <Widget>[];
    for (final section in layout.shown) {
      final widget = _sectionWidget(context, repo, pageScope, section);
      if (widget == null) continue;
      if (children.isNotEmpty) children.add(const SizedBox(height: 12));
      children.add(
        KeyedSubtree(key: ValueKey('dash_section_${section.id}'), child: widget),
      );
    }
    if (children.isEmpty) {
      children.add(
        CardBox(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              const Icon(Icons.dashboard_customize_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text('No dashboard sections shown'.tr)),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, Taps.minHeight),
                ),
                onPressed: () => _showLayoutEditor(context, repo),
                child: Text('Customize dashboard'.tr),
              ),
            ],
          ),
        ),
      );
    }
    return children;
  }

  Widget? _sectionWidget(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
    DashboardSection section,
  ) {
    final (rangeFrom, rangeTo) = _dashboardBounds();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final compactLayout = MediaQuery.sizeOf(context).width < 360;
    final now = DateTime.now();
    return switch (section) {
      DashboardSection.profit => _smallProfitCard(
        context: context,
        summary: repo.summary(
          from: rangeFrom,
          to: rangeTo,
          scope: pageScope,
        ),
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      DashboardSection.forecast => _forecastCard(
        context: context,
        forecast: Ledger.forecastMonth(
          repo.summary(from: J.startOfMonth(now), to: now, scope: pageScope),
          now: now,
        ),
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      DashboardSection.upcoming => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle('Upcoming', icon: Icons.timeline_rounded),
          _timelineCard(context, repo, pageScope, onSurface),
        ],
      ),
      DashboardSection.breakdown => _breakdownSection(
        context,
        repo,
        pageScope,
        rangeFrom,
        rangeTo,
      ),
      DashboardSection.budgets => _budgetsSection(
        context: context,
        repo: repo,
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      DashboardSection.trend => _trendSection(context, repo, pageScope),
      DashboardSection.recent => _recentSection(context, repo, pageScope),
      DashboardSection.receivables => _receivablesSection(
        context: context,
        repo: repo,
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      DashboardSection.cash => _cashSection(
        context: context,
        repo: repo,
        onSurface: onSurface,
        compactLayout: compactLayout,
      ),
      DashboardSection.pending => _pendingSection(context, repo),
      DashboardSection.customers => _customersSection(context, repo),
    };
  }

  Widget? _breakdownSection(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
    DateTime? from,
    DateTime? to,
  ) {
    final expense = repo.byCategory(
      from: from,
      to: to,
      kind: TxnKind.expense,
      scope: pageScope,
    );
    final income = repo.byCategory(
      from: from,
      to: to,
      kind: TxnKind.income,
      scope: pageScope,
    );
    if (expense.isEmpty && income.isEmpty) return null;
    return _DualDonutSection(expenseData: expense, incomeData: income);
  }

  Widget _trendSection(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    // Approved compact category donut for the current Jalali month.
    // Same basis as the breakdown section: recorded expenses and
    // recognized income by category (subcategories rolled into parents).
    final now = DateTime.now();
    final from = J.startOfMonth(now);
    final to = J.endOfMonth(now);
    return CollapsibleCard(
      title: 'Income and expense chart',
      icon: Icons.donut_large_rounded,
      // The chart is the headline of the specified dashboard:
      // open by default, unlike the collapsible lists under it.
      initiallyExpanded: true,
      headerPadding: const EdgeInsets.fromLTRB(14, 2, 12, 2),
      // No month summary here: the dashboard header already shows the
      // current month, and repeating it in the card is clutter (and
      // overflowed the header row on narrow phones).
      bodyPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: CategoryDonutChart(
        expenseData: repo.byCategory(
          from: from,
          to: to,
          kind: TxnKind.expense,
          scope: pageScope,
        ),
        incomeData: repo.byCategory(
          from: from,
          to: to,
          kind: TxnKind.income,
          scope: pageScope,
        ),
      ),
    );
  }

  Widget _countSummary(BuildContext context, int count) {
    final scheme = Theme.of(context).colorScheme;
    // A visible chip, not a bare digit stranded by the chevron; the
    // Persian «۰» glyph is tiny in Vazirmatn, so a zero is scaled up
    // to read at the same weight as any other count.
    return Container(
      key: const ValueKey('pending_count_chip'),
      constraints: const BoxConstraints(minWidth: 28),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        Fmt.number(count),
        textAlign: TextAlign.center,
        style: TextStyle(
          // Zero at title size: Vazirmatn's «۰» is a tiny dot.
          fontSize: count == 0 ? FontSizes.title : FontSizes.body,
          height: 1,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface.withValues(alpha: 0.85),
        ),
      ),
    );
  }

  /// Bank-SMS queue awaiting review («پیامک بانکی»), as a collapsible
  /// card with the pending count in its header. The queue itself is
  /// unscoped (personal/business is chosen during review), so the
  /// section can be shown, hidden and reordered from Customize in
  /// either scope; it is on by default on personal, off on business.
  /// Expanding lists at most five queued messages — the full queue
  /// (36 on his phone) made the dashboard endless — and the footer
  /// button (or the empty state) opens the full bank-SMS page; the
  /// Settings entry stays as well.
  Widget _pendingSection(BuildContext context, AppRepository repo) {
    final pending = repo.smsSuggestions;
    final visible = pending.take(5).toList();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final semantic = SemanticColors.of(context);
    return CollapsibleCard(
      title: 'Bank SMS',
      icon: Icons.sms_outlined,
      summary: _countSummary(context, pending.length),
      headerPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
      bodyPadding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
      child: pending.isEmpty
          ? InkWell(
              key: const ValueKey('dashboard_bank_sms_open'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SmsPage()),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 14,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 18,
                      color: semantic.revenue,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No unregistered transactions'.tr,
                        style: const TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, size: 18),
                  ],
                ),
              ),
            )
          : Column(
              key: const ValueKey('dashboard_bank_sms_list'),
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < visible.length; i++) ...[
                  _pendingRow(context, visible[i], onSurface, semantic),
                  if (i != visible.length - 1)
                    Divider(height: 1, color: Theme.of(context).dividerColor),
                ],
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    key: const ValueKey('dashboard_bank_sms_open'),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, Taps.minHeight),
                    ),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SmsPage()),
                    ),
                    icon: const Icon(Icons.sms_outlined, size: 16),
                    label: Text(
                      pending.length > visible.length
                          ? 'Open all ({count})'.trArgs({
                              'count': pending.length,
                            })
                          : 'Open'.tr,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _pendingRow(
    BuildContext context,
    ParsedSms sms,
    Color onSurface,
    SemanticColors semantic,
  ) {
    final deposit = sms.direction == SmsDirection.deposit;
    final color = deposit
        ? semantic.revenue
        : sms.direction == SmsDirection.withdraw
        ? semantic.expense
        : semantic.warning;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SmsPage(openReviewKey: sms.key),
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Taps.minHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              Icon(
                deposit
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
                size: 18,
                color: color,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      sms.bankName?.tr ?? sms.direction.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: FontSizes.body,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${sms.direction.label} • ${J.d(sms.message.date)} • '
                      '${Fmt.clock(sms.message.date)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        color: SemanticColors.of(context).muted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                Money.text(
                  sms.direction == SmsDirection.withdraw
                      ? -sms.amount
                      : sms.amount,
                  currency: sms.currency,
                  signed: sms.direction != SmsDirection.unknown,
                  compact: true,
                ),
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Business customer counts: total, active, expiring, and near the
  /// volume limit. Near-limit is volume-based only; subscriptions
  /// without recorded volume are footnoted, never guessed.
  Widget _customersSection(BuildContext context, AppRepository repo) {
    final stats = _customerStatsFor(repo);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final semantic = SemanticColors.of(context);
    // Aligned 2x2 grid: both cells in a row stretch to the same
    // height, so labels, values and the detail line sit on shared
    // baselines instead of drifting apart (the expiring count was
    // clipped at the card edge and the near-limit zero floated far
    // from its label on the phone).
    Widget metricRow(Widget first, Widget second) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: first),
          const SizedBox(width: 8),
          Expanded(child: second),
        ],
      ),
    );
    return CardBox(
      onTap: () => widget.onNavigate(1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          metricRow(
            _customerMetric(
              context,
              label: 'Total customers',
              count: stats.total,
              color: onSurface,
            ),
            _customerMetric(
              context,
              label: 'Active customers',
              count: stats.active,
              color: semantic.revenue,
            ),
          ),
          const SizedBox(height: 8),
          metricRow(
            _customerMetric(
              context,
              label: 'Customers expiring soon',
              count: stats.expiring,
              color: semantic.warning,
              reserveDetail: true,
            ),
            _customerMetric(
              context,
              label: 'Customers near volume limit',
              count: stats.nearVolumeLimit,
              color: semantic.expense,
              detail: '80% or more used'.tr,
            ),
          ),
          if (stats.missingVolumeSubscriptions > 0) ...[
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: SemanticColors.of(context).muted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Volume not recorded for {count} subscriptions'.trArgs({
                        'count': stats.missingVolumeSubscriptions,
                      }),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        height: 1.3,
                        color: SemanticColors.of(context).muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _customerMetric(
    BuildContext context, {
    required String label,
    required int count,
    required Color color,
    String? detail,
    bool reserveDetail = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final onSurface = scheme.onSurface;
    return Semantics(
      label: '${label.tr}: ${Fmt.number(count)}',
      child: ExcludeSemantics(
        child: Container(
          key: ValueKey('customer_metric_$label'),
          // Compact cell: label and value grouped tightly instead
          // of a big empty box with the value floating far below
          // its label (phone screenshot).
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
            border: Border.all(
              color: onSurface.withValues(alpha: 0.06),
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Single-line label that auto-shrinks to fit («مشتریان
              // در حال محدود شدن» included): every cell's label is
              // one line at the same height, so values line up and
              // no cell carries a reserved empty second line.
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    label.tr,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      height: 1.25,
                      fontWeight: FontWeight.w700,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 1),
              // Explicit line height + forced strut: Vazirmatn
              // Persian digits (۱, ۰) extend past the default line
              // box and were clipped top/bottom on the phone. The
              // cell padding keeps the value off the card edge.
              Text(
                Fmt.number(count),
                key: ValueKey('customer_count_$label'),
                maxLines: 1,
                softWrap: false,
                strutStyle: const StrutStyle(
                  fontSize: FontSizes.display,
                  height: 1.2,
                  forceStrutHeight: true,
                ),
                style: TextStyle(
                  // Display size for every count; a lone zero goes
                  // hero size inside the same line box, because
                  // Vazirmatn's «۰» read as a tiny red dot beside
                  // ۵۸/۳۵/۱ on the phone. Layout height is unchanged.
                  fontSize: count == 0 ? FontSizes.hero : FontSizes.display,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: color,
                ),
              ),
              if (detail != null || reserveDetail) ...[
                const SizedBox(height: 1),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 16),
                  child: detail == null
                      ? null
                      : Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            height: 1.3,
                            color: SemanticColors.of(context).muted,
                          ),
                        ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _recentSection(
    BuildContext context,
    AppRepository repo,
    TxnScope pageScope,
  ) {
    final recent = repo.scopeTxns(pageScope).take(10).toList();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return CollapsibleCard(
      title: '10 recent transactions',
      icon: Icons.receipt_long_outlined,
      // No summary count: the title already says 10, and repeating it
      // on the other side of the row was pure noise.
      headerPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
      bodyPadding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (recent.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Text(
                'No transactions yet'.tr,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w600,
                  color: onSurface.withValues(alpha: 0.7),
                ),
              ),
            )
          else
            for (var i = 0; i < recent.length; i++) ...[
              SwipeActions(
                actions: txnSwipeActions(context, recent[i], repo),
                child: TxnTile(
                  txn: recent[i],
                  categoryName: repo.categoryName(recent[i].categoryId),
                  customerName: repo.customerName(recent[i].customerId),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          TransactionEditPage(existing: recent[i]),
                    ),
                  ),
                ),
              ),
              if (i != recent.length - 1)
                Divider(height: 1, color: Theme.of(context).dividerColor),
            ],
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, Taps.minHeight),
              ),
              onPressed: () {
                repo.setScopeFilter(pageScope);
                widget.onNavigate(2);
              },
              child: Text('All'.tr),
            ),
          ),
        ],
      ),
    );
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
              Flexible(
                child: InkWell(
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
                        color: SemanticColors.of(context).primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                        _periodLabel(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: onSurface.withValues(alpha: 0.78),
                        ),
                        ),
                      ),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 18,
                        color: SemanticColors.of(context).muted,
                      ),
                    ],
                  ),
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
                  fontWeight: FontWeight.w700,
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
                color: SemanticColors.of(context).muted,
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
                    fontWeight: FontWeight.w700,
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
                  color: SemanticColors.of(context).muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'If this pace continues'.tr,
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: SemanticColors.of(context).muted,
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
                  fontWeight: FontWeight.w700,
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
              const SizedBox(width: 12),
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
              color: SemanticColors.of(context).muted,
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
                '${sub.planName.tr} • ${Fmt.relativeExpiry(days)} • ${J.d(sub.endDate)}',
            onTap: customer == null
                ? () => widget.onNavigate(1)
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
            color: semantic.debtor,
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
                  color: SemanticColors.of(context).muted,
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
                            color: SemanticColors.of(context).muted,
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
                    // chevron_right_rounded mirrors itself in RTL
                    // (matchTextDirection); picking chevron_left by hand
                    // flipped it twice.
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _budgetsSection({
    required BuildContext context,
    required AppRepository repo,
    required Color onSurface,
    required bool compactLayout,
  }) {
    final usages = repo.budgetUsages();
    if (usages.isEmpty) {
      return CardBox(
        onTap: () => showLedgerSheet<void>(
          context,
          builder: (_) => const BudgetEditSheet(),
        ),
        child: Row(
          children: [
            Icon(
              Icons.pie_chart_outline_rounded,
              size: 18,
              color: SemanticColors.of(context).primary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Monthly budgets'.tr,
                style: const TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const Icon(Icons.add_rounded, size: 20),
          ],
        ),
      );
    }
    final tightest = usages
        .map((u) => u.ratio)
        .fold<double>(0, (a, b) => a > b ? a : b);
    return CollapsibleCard(
      title: 'Monthly budgets',
      icon: Icons.pie_chart_outline_rounded,
      summary: Text(
        Fmt.percent(tightest.clamp(0.0, 1.0)),
        style: TextStyle(
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w700,
          color: tightest >= 1
              ? SemanticColors.of(context).expense
              : onSurface.withValues(alpha: 0.85),
        ),
      ),
      bodyPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final u in usages.take(4))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          u.categoryName.tr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: FontSizes.caption,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          '${Money.text(u.spent, compact: true)} / ${Money.text(u.budget.limit, compact: true)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: SemanticColors.of(context).muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      minHeight: 6,
                      value: u.ratio.clamp(0.0, 1.0),
                      backgroundColor: onSurface.withValues(alpha: 0.08),
                      color: switch (u.level) {
                        2 => SemanticColors.of(context).expense,
                        1 => SemanticColors.of(context).warning,
                        _ => SemanticColors.of(context).revenue,
                      },
                    ),
                  ),
                ],
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => showLedgerSheet<void>(
                context,
                builder: (_) => const BudgetEditSheet(),
              ),
              style: TextButton.styleFrom(
                minimumSize: const Size(48, Taps.minHeight),
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text('New budget'.tr),
            ),
          ),
        ],
      ),
    );
  }

  Widget _receivablesSection({
    required BuildContext context,
    required AppRepository repo,
    required Color onSurface,
    required bool compactLayout,
  }) {
    final totals = repo.totals;
    Widget tile(String label, double value, Color color, String sub) =>
        CardBox(
          onTap: () => widget.onNavigate(1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label.tr,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: SemanticColors.of(context).muted,
                ),
              ),
              const SizedBox(height: 6),
              CopyMoney(
                value: value,
                child: OdometerMoney(
                  value,
                  compact: compactLayout,
                  style: TextStyle(
                    fontSize: FontSizes.title,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                sub,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: SemanticColors.of(context).muted,
                ),
              ),
            ],
          ),
        );
    final receivable = tile(
      'Business receivables',
      totals.receivable,
      SemanticColors.of(context).receivable,
      '{count} debtors'.trArgs({'count': totals.debtorsCount}),
    );
    final payable = tile(
      'Business payables',
      totals.payable,
      SemanticColors.of(context).info,
      '{count} creditors'.trArgs({'count': totals.creditorsCount}),
    );
    if (compactLayout) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [receivable, const SizedBox(height: 10), payable],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: receivable),
          const SizedBox(width: 10),
          Expanded(child: payable),
        ],
      ),
    );
  }

  Widget _cashSection({
    required BuildContext context,
    required AppRepository repo,
    required Color onSurface,
    required bool compactLayout,
  }) {
    return CardBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Business cash balance (today)'.tr,
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: SemanticColors.of(context).muted,
            ),
          ),
          const SizedBox(height: 6),
          CopyMoney(
            value: repo.cashBalance,
            child: OdometerMoney(
              repo.cashBalance,
              compact: compactLayout,
              style: TextStyle(
                fontSize: FontSizes.title,
                fontWeight: FontWeight.w700,
                color: SemanticColors.of(context).cash,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            repo.futureNetCash.abs() > 0.5
                ? 'Excludes future-dated net cash: {amount}'.trArgs({
                    'amount': Money.text(
                      repo.futureNetCash,
                      compact: true,
                      signed: true,
                    ),
                  })
                : 'Cash + bank'.tr,
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: SemanticColors.of(context).muted,
            ),
          ),
        ],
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
                  color: SemanticColors.of(context).muted,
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
                    ? SemanticColors.of(context).primary
                    : SemanticColors.of(context).muted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? SemanticColors.of(context).primary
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
class _DualDonutSection extends StatelessWidget {
  const _DualDonutSection({
    required this.expenseData,
    required this.incomeData,
  });

  final Map<String, double> expenseData;
  final Map<String, double> incomeData;

  @override
  Widget build(BuildContext context) {
    // One category palette everywhere: the approved donut colours,
    // so a category is the same colour in the donut above and in
    // this breakdown (chartPalette is for generic chart series).
    const palette = DonutColors.palette;
    final expense = _entries(expenseData);
    final income = _entries(incomeData);
    if (expense.isEmpty && income.isEmpty) return const SizedBox.shrink();
    return CardBox(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (expense.isNotEmpty)
            _BreakdownBlock(
              key: const ValueKey('expense_breakdown'),
              title: 'Recorded expenses'.tr,
              icon: Icons.trending_down_rounded,
              accent: SemanticColors.of(context).expense,
              entries: expense,
              palette: palette,
            ),
          if (expense.isNotEmpty && income.isNotEmpty) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: Theme.of(context).dividerColor),
            const SizedBox(height: 12),
          ],
          if (income.isNotEmpty)
            _BreakdownBlock(
              title: 'Income by category'.tr,
              icon: Icons.trending_up_rounded,
              accent: SemanticColors.of(context).revenue,
              entries: income,
              palette: palette,
            ),
        ],
      ),
    );
  }

  static List<MapEntry<String, double>> _entries(Map<String, double> data) =>
      data.entries.where((e) => e.value > 0).toList()
        ..sort((a, b) => b.value.compareTo(a.value));
}

class _BreakdownBlock extends StatefulWidget {
  const _BreakdownBlock({
    super.key,
    required this.title,
    required this.icon,
    required this.accent,
    required this.entries,
    required this.palette,
  });

  final String title;
  final IconData icon;
  final Color accent;
  final List<MapEntry<String, double>> entries;
  final List<Color> palette;

  @override
  State<_BreakdownBlock> createState() => _BreakdownBlockState();
}

class _BreakdownBlockState extends State<_BreakdownBlock> {
  /// Collapsed by default: only the top 3 categories per side, so the
  /// breakdown never pushes the rest of the dashboard off screen.
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final title = widget.title;
    final icon = widget.icon;
    final accent = widget.accent;
    final entries = widget.entries;
    final palette = widget.palette;
    final total = entries.fold<double>(0, (sum, e) => sum + e.value);
    final shown = (_expanded ? entries : entries.take(3)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < shown.length; i++) ...[
          _DonutLegendRow(
            color: palette[i % palette.length],
            label: shown[i].key.tr,
            amount: shown[i].value,
            share: total <= 0 ? 0 : shown[i].value / total,
          ),
          if (i != shown.length - 1) const SizedBox(height: 7),
        ],
        if (entries.length > 3)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              icon: Icon(
                _expanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18,
              ),
              label: Text((_expanded ? 'Show less' : 'More').tr),
            ),
          ),
      ],
    );
  }
}

class _DonutLegendRow extends StatelessWidget {
  const _DonutLegendRow({
    required this.color,
    required this.label,
    required this.amount,
    required this.share,
  });

  final Color color;
  final String label;
  final double amount;
  final double share;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: FontSizes.caption,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              Fmt.percent(share),
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontSize: FontSizes.caption,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: Money.text(amount),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: Text(
                  Money.text(amount, compact: true, withSymbol: false),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.82),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            minHeight: 3.5,
            value: share.clamp(0.0, 1.0),
            backgroundColor: onSurface.withValues(alpha: 0.06),
            color: color.withValues(alpha: 0.85),
          ),
        ),
      ],
    );
  }
}
