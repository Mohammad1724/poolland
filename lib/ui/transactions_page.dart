import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/debounce.dart';
import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import '../core/money.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'design.dart';
import 'forms/transaction_edit_page.dart';
import 'widgets/txn_actions.dart';
import 'widgets/widgets.dart';

import '../core/localization.dart';

enum _TxnDirectionTab { all, inflows, outflows }

class TransactionsPage extends StatefulWidget {
  const TransactionsPage({super.key, this.controller});

  /// Owned by the shell, so tapping the already-open tab can scroll this page
  /// back to the top. Tests and other callers can leave it null.
  final ScrollController? controller;

  @override
  State<TransactionsPage> createState() => _TransactionsPageState();
}

class _TransactionsPageState extends State<TransactionsPage> {
  final _searchDebouncer = Debouncer();
  final _searchController = TextEditingController();
  int _monthOffset = 0; // 0 = current month
  TxnKind? _kind;
  _TxnDirectionTab _directionTab = _TxnDirectionTab.all;
  String _q = '';
  bool _filtersOpen = false;
  bool _searchAllMonths = true;

  @override
  void dispose() {
    _searchDebouncer.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    final query = value.trim().toLowerCase();
    _searchDebouncer.cancel();
    if (query.isEmpty) {
      if (_q.isNotEmpty) setState(() => _q = '');
      return;
    }
    _searchDebouncer.run(() {
      if (mounted) setState(() => _q = query);
    });
  }

  void _clearSearchAndFilters() {
    _searchDebouncer.cancel();
    _searchController.clear();
    context.read<AppRepository>().setScopeFilter(null);
    setState(() {
      _q = '';
      _kind = null;
      _directionTab = _TxnDirectionTab.all;
    });
  }

  /// Number of filters currently narrowing the list (scope + type +
  /// direction). Shown on the filter button badge so the state stays
  /// visible while the chips themselves are tucked away inside the
  /// panel; Reset enables on the same count it clears.
  int get _activeFilterCount =>
      (context.read<AppRepository>().scopeFilter == null ? 0 : 1) +
      (_kind == null ? 0 : 1) +
      (_directionTab == _TxnDirectionTab.all ? 0 : 1);

  /// Kind and direction must never contradict (an expense kind under
  /// the inflows tab showed an empty list with no explanation):
  /// picking a kind moves the tab, picking a tab drops a kind that
  /// cannot appear under it.
  void _selectKind(TxnKind? kind) {
    setState(() {
      _kind = kind;
      _directionTab = switch (kind) {
        TxnKind.income || TxnKind.receive => _TxnDirectionTab.inflows,
        TxnKind.expense ||
        TxnKind.refund ||
        TxnKind.payablePayment => _TxnDirectionTab.outflows,
        _ => _TxnDirectionTab.all,
      };
    });
  }

  void _selectDirection(_TxnDirectionTab tab) {
    setState(() {
      _directionTab = tab;
      final kind = _kind;
      if (kind == null) return;
      final inflowKind = kind == TxnKind.income || kind == TxnKind.receive;
      final outflowKind =
          kind == TxnKind.expense ||
          kind == TxnKind.refund ||
          kind == TxnKind.payablePayment;
      if ((tab == _TxnDirectionTab.inflows && !inflowKind) ||
          (tab == _TxnDirectionTab.outflows && !outflowKind)) {
        _kind = null;
      }
    });
  }

  void _resetFilters() {
    context.read<AppRepository>().setScopeFilter(null);
    setState(() {
      _kind = null;
      _directionTab = _TxnDirectionTab.all;
    });
  }

  Widget _filterGroupLabel(String label) => FilterPanelLabel(label);

  Widget _buildDirectionTabBar(BuildContext context) {
    final items = <(_TxnDirectionTab, String, Color)>[
      (_TxnDirectionTab.all, 'All'.tr, SemanticColors.of(context).primary),
      (
        _TxnDirectionTab.inflows,
        'Inflows'.tr,
        SemanticColors.of(context).revenue,
      ),
      (
        _TxnDirectionTab.outflows,
        'Outflows'.tr,
        SemanticColors.of(context).expense,
      ),
    ];

    return Container(
      constraints: const BoxConstraints(minHeight: 54),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      child: Row(
        children: [
          for (final (tab, label, color) in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _selectDirection(tab),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _directionTab == tab
                        ? color.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      fontWeight: _directionTab == tab
                          ? FontWeight.w700
                          : FontWeight.w600,
                      color: _directionTab == tab
                          ? color
                          : SemanticColors.of(context).muted,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final monthStart = J.startOfMonth(
      J.addMonths(DateTime.now(), _monthOffset),
    );
    final monthEnd = J.endOfMonth(monthStart);
    final summary = repo.summary(
      from: monthStart,
      to: monthEnd,
      scope: repo.scopeFilter,
    );

    final startBound = J.startOfDay(monthStart);
    final endBound = J.endOfDay(monthEnd);
    final q = _q.isEmpty ? null : Fmt.normalizeDigits(_q.toLowerCase());

    final list = repo.scopeTxns(repo.scopeFilter).where((t) {
      final enforceMonthBounds = q == null || !_searchAllMonths;
      if (enforceMonthBounds &&
          (t.date.isBefore(startBound) || t.date.isAfter(endBound))) {
        return false;
      }
      if (_directionTab == _TxnDirectionTab.outflows &&
          t.kind != TxnKind.expense &&
          t.kind != TxnKind.refund &&
          t.kind != TxnKind.payablePayment) {
        return false;
      }
      if (_directionTab == _TxnDirectionTab.inflows &&
          t.kind != TxnKind.income &&
          t.kind != TxnKind.receive) {
        return false;
      }
      if (_kind != null && t.kind != _kind) return false;
      if (q != null) {
        final matchNote =
            Fmt.normalizeDigits(t.note.toLowerCase()).contains(q) ||
            Fmt.normalizeDigits(t.note.tr.toLowerCase()).contains(q);
        final matchCustomer = Fmt.normalizeDigits(
          repo.customerName(t.customerId).toLowerCase(),
        ).contains(q);
        final matchCategory = Fmt.normalizeDigits(
          repo.categoryName(t.categoryId).toLowerCase(),
        ).contains(q);
        // Kind label too: a correction has no category and its stored
        // note prefix is English, so «اصلاح مانده» must match the kind.
        final matchKind =
            Fmt.normalizeDigits(t.kind.label.toLowerCase()).contains(q) ||
            Fmt.normalizeDigits(t.kind.shortLabel.toLowerCase()).contains(q);
        final matchAmount = t.amount.toStringAsFixed(0).contains(q);
        final smsBank = repo.smsHistoryForTxn(t.id)?.bankName ?? '';
        final matchBank =
            smsBank.isNotEmpty &&
            (Fmt.normalizeDigits(smsBank.toLowerCase()).contains(q) ||
                Fmt.normalizeDigits(smsBank.tr.toLowerCase()).contains(q));
        if (!matchNote &&
            !matchCustomer &&
            !matchCategory &&
            !matchKind &&
            !matchAmount &&
            !matchBank) {
          return false;
        }
      }
      return true;
    }).toList();

    // Group by date
    final groups = <String, List<Txn>>{};
    for (final t in list) {
      final key = J.d(t.date);
      groups.putIfAbsent(key, () => []).add(t);
    }
    // Materialized once so the list below can lazily build only the days that
    // are actually on screen.
    final groupList = groups.entries.toList(growable: false);
    final hasActiveFilters =
        _q.isNotEmpty ||
        _activeFilterCount > 0 ||
        _directionTab != _TxnDirectionTab.all;

    return Column(
      children: [
        // Month navigation bar
        Container(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Previous month'.tr,
                onPressed: () => setState(() => _monthOffset--),
                icon: Icon(
                  Directionality.of(context) == TextDirection.rtl
                      ? Icons.chevron_right_rounded
                      : Icons.chevron_left_rounded,
                  textDirection: TextDirection.ltr,
                ),
              ),
              Expanded(
                child: Center(
                  child: Column(
                    children: [
                      Text(
                        J.mLabel(monthStart),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      // Two clean stat lines, each auto-shrinking —
                      // the old joined sentence wrapped awkwardly and
                      // read reversed around the compact amounts.
                      // Labels say received/paid (the cash figures
                      // they are) and semantics carry the full
                      // amounts plus the scope they cover.
                      Semantics(
                        label:
                            '${J.mLabel(monthStart)} • '
                            '${repo.scopeFilter?.label ?? 'All'.tr}: '
                            '${'Income received'.tr} ${Money.text(summary.income)}, '
                            '${'Expenses paid'.tr} ${Money.text(summary.expensePaid)}',
                        child: ExcludeSemantics(
                          child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          children: [
                            Text(
                              key: const ValueKey('txn_month_income'),
                              '${'Income received'.tr}  '
                              '${Money.text(summary.income, compact: true)}',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: SemanticColors.of(context).revenue,
                              ),
                            ),
                            Text(
                              key: const ValueKey('txn_month_expense'),
                              '${'Expenses paid'.tr}  '
                              '${Money.text(summary.expensePaid, compact: true)}',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: SemanticColors.of(context).expense,
                              ),
                            ),
                          ],
                        ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Next month'.tr,
                onPressed: _monthOffset < 0
                    ? () => setState(() => _monthOffset++)
                    : null,
                icon: Icon(
                  Directionality.of(context) == TextDirection.rtl
                      ? Icons.chevron_left_rounded
                      : Icons.chevron_right_rounded,
                  textDirection: TextDirection.ltr,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              _buildDirectionTabBar(context),
              const SizedBox(height: 8),
              // Search stays in view; the filter chips moved into a panel
              // behind the button below, so the list gets the space instead.
              Row(
                children: [
                  Expanded(
                    child: SearchField(
                      controller: _searchController,
                      hint: 'Search...',
                      semanticLabel:
                          'Search descriptions, customers, and categories...',
                      onChanged: _onSearchChanged,
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  FilterToggleButton(
                    activeCount: _activeFilterCount,
                    expanded: _filtersOpen,
                    onPressed: () =>
                        setState(() => _filtersOpen = !_filtersOpen),
                  ),
                ],
              ),
              if (q != null) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AppFilterChip(
                    key: const ValueKey('txn_search_all_months_chip'),
                    selected: _searchAllMonths,
                    onSelected: (v) => setState(() => _searchAllMonths = v),
                    label: Text(
                      'Search in all months'.tr,
                      style: const TextStyle(fontSize: FontSizes.caption),
                    ),
                  ),
                ),
              ],
              if (_activeFilterCount > 0 && !_filtersOpen) ...[
                const SizedBox(height: Insets.sm),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                    children: [
                      if (repo.scopeFilter != null) ...[
                        FilterPill(
                          label: repo.scopeFilter!.label,
                          icon: Icons.pie_chart_outline_rounded,
                          onClear: () => repo.setScopeFilter(null),
                        ),
                        const SizedBox(width: Insets.sm),
                      ],
                      if (_kind != null) ...[
                        FilterPill(
                          label: _kind!.shortLabel,
                          icon: _kind!.icon,
                          onClear: () => _selectKind(null),
                        ),
                        const SizedBox(width: Insets.sm),
                      ],
                      ],
                    ),
                  ),
                ),
              ],
              AnimatedSize(
                duration: Motion.adaptive(context, Motion.expand),
                curve: Curves.easeOut,
                alignment: Alignment.topCenter,
                child: _filtersOpen
                    ? Padding(
                        padding: const EdgeInsets.only(top: Insets.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _filterGroupLabel('Scope'),
                            const SizedBox(height: Insets.sm),
                            Wrap(
                              spacing: Insets.sm,
                              runSpacing: Insets.sm,
                              children: [
                                for (final opt in <TxnScope?>[
                                  null,
                                  TxnScope.personal,
                                  TxnScope.business,
                                ])
                                  AppChoiceChip(
                                    icon: switch (opt) {
                                      null => Icons.apps_rounded,
                                      TxnScope.personal =>
                                        Icons.person_outline_rounded,
                                      TxnScope.business =>
                                        Icons.storefront_outlined,
                                    },
                                    label: Text(
                                      opt == null ? 'All'.tr : opt.label,
                                    ),
                                    showCheckmark: false,
                                    selected: repo.scopeFilter == opt,
                                    onSelected: (_) => repo.setScopeFilter(opt),
                                  ),
                              ],
                            ),
                            const SizedBox(height: Insets.md),
                            _filterGroupLabel('Type'),
                            const SizedBox(height: Insets.sm),
                            Wrap(
                              spacing: Insets.sm,
                              runSpacing: Insets.sm,
                              children: [
                                AppChoiceChip(
                                  label: Text('All'.tr),
                                  showCheckmark: false,
                                  selected: _kind == null,
                                  onSelected: (_) => _selectKind(null),
                                ),
                                for (final k in TxnKind.values)
                                  AppChoiceChip(
                                    icon: k.icon,
                                    label: Text(k.shortLabel),
                                    showCheckmark: false,
                                    selected: _kind == k,
                                    onSelected: (_) => _selectKind(k),
                                  ),
                              ],
                            ),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: TextButton.icon(
                                onPressed: _activeFilterCount == 0
                                    ? null
                                    : _resetFilters,
                                icon: const Icon(
                                  Icons.restart_alt_rounded,
                                  size: 16,
                                ),
                                label: Text('Reset'.tr),
                              ),
                            ),
                          ],
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: list.isEmpty
              ? EmptyState(
                  onRefresh: () => repo.refreshAll(),
                  icon: Icons.receipt_long_outlined,
                  title: hasActiveFilters
                      ? 'No items found'
                      : 'No transactions this month',
                  text: hasActiveFilters
                      ? 'Try a different search or filter.'
                      : 'Tap + to record a sale, receipt, or expense.',
                  actionLabel: hasActiveFilters
                      ? 'Clear search and filters'
                      : null,
                  onAction: hasActiveFilters ? _clearSearchAndFilters : null,
                )
              : RepaintBoundary(
                  child: RefreshIndicator(
                    onRefresh: () => repo.refreshAll(),
                    color: SemanticColors.of(context).primary,
                    child: ListView.builder(
                      controller: widget.controller,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, Insets.listBottom),
                      // Build a bit beyond the viewport so fast flings over long
                      // histories never show blank space.
                      // ignore: deprecated_member_use
                      cacheExtent: 600,
                      itemCount: groupList.length,
                      itemBuilder: (context, groupIndex) {
                        final entry = groupList[groupIndex];
                        // An adjustment signs by direction (debt up
                        // positive, down negative), like its tile;
                        // every other kind keeps the in/out sign.
                        final dayTotal = entry.value.fold<double>(
                          0,
                          (a, t) =>
                              a +
                              (t.kind == TxnKind.adjustment
                                  ? Ledger.balanceEffect(t)
                                  : t.kind == TxnKind.expense ||
                                        t.kind == TxnKind.refund ||
                                        t.kind == TxnKind.payablePayment
                                  ? -Ledger.base(t)
                                  : Ledger.base(t)),
                        );
                        return EnterMotion(
                          index: groupIndex,
                          child: RepaintBoundary(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    4,
                                    12,
                                    4,
                                    6,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          J.dFull(entry.value.first.date),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: FontSizes.caption,
                                            fontWeight: FontWeight.w700,
                                            color: onSurface.withValues(
                                              alpha: 0.72,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth:
                                              MediaQuery.sizeOf(context).width <
                                                  360
                                              ? 110
                                              : 180,
                                        ),
                                        // Fitted, never ellipsized: a
                                        // truncated digit is a wrong
                                        // amount, not a shorter one.
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment:
                                              AlignmentDirectional.centerEnd,
                                          child: Text(
                                            Money.text(
                                              dayTotal,
                                              compact: true,
                                              signed: true,
                                            ),
                                            maxLines: 1,
                                            softWrap: false,
                                            textDirection: TextDirection.ltr,
                                            textAlign: TextAlign.end,
                                            style: TextStyle(
                                              fontSize: FontSizes.caption,
                                              fontWeight: FontWeight.w700,
                                              color: dayTotal > 0
                                                  ? SemanticColors.of(context)
                                                        .revenue
                                                  : dayTotal < 0
                                                  ? SemanticColors.of(context)
                                                        .expense
                                                  : SemanticColors.of(
                                                      context,
                                                    ).muted,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Card(
                                  // Clips the swipe hint to the card's rounded corners,
                                  // so a row can slide without spilling over the edge.
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    children: [
                                      for (
                                        var i = 0;
                                        i < entry.value.length;
                                        i++
                                      ) ...[
                                        // The same swipe-reveal actions as the
                                        // dashboard and the customer
                                        // statement: edit, duplicate, delete. One
                                        // gesture vocabulary for every transaction row
                                        // in the app, which is also what the gesture
                                        // tour promises.
                                        SwipeActions(
                                          key: ValueKey(
                                            'txn-swipe-${entry.value[i].id}',
                                          ),
                                          actions: txnSwipeActions(
                                            context,
                                            entry.value[i],
                                            repo,
                                          ),
                                          child: TxnTile(
                                            showDate: false,
                                            compactSubtitle: true,
                                            txn: entry.value[i],
                                            categoryName: repo.categoryName(
                                              entry.value[i].categoryId,
                                            ),
                                            customerName: repo.customerName(
                                              entry.value[i].customerId,
                                            ),
                                            onTap: () => Navigator.push(
                                              context,
                                              MaterialPageRoute(
                                                builder: (_) =>
                                                    TransactionEditPage(
                                                      existing: entry.value[i],
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (i != entry.value.length - 1)
                                          Divider(
                                            height: 1,
                                            color: Theme.of(context)
                                                .dividerColor,
                                          ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
