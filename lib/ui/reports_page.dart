import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';

import 'design.dart';

import 'package:provider/provider.dart';

import '../core/backup.dart';
import '../core/csv_export.dart';
import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../core/sms/sms_models.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/pdf_service.dart';
import '../data/repository.dart';
import 'customer_detail_page.dart';
import 'forms/transaction_edit_page.dart';
import 'motion_kit.dart';
import 'widgets/common_charts.dart';
import 'widgets/date_picker.dart';
import 'widgets/period_chart.dart';
import 'widgets/progress_dialog.dart';
import 'widgets/widgets.dart';

class ReportsPage extends StatefulWidget {
  const ReportsPage({super.key, this.controller});

  final ScrollController? controller;

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

enum _Range {
  daily,
  weekly,
  thisMonth,
  all,
  lastMonth,
  threeMonths,
  sixMonths,
  thisYear,
  custom,
}

enum _ReportTab { stats, categories, sources }

enum _CategoryFilter { all, expense, income }

class _CategoryStat {
  final String id;
  final String name;
  final TxnKind kind;
  final double amount;
  final int txnCount;
  final Map<String, double> subcategories;
  final List<Txn> transactions;

  const _CategoryStat({
    required this.id,
    required this.name,
    required this.kind,
    required this.amount,
    required this.txnCount,
    required this.subcategories,
    required this.transactions,
  });
}

class _SourceStat {
  final String key;
  final String title;
  final String? cardMask;
  final IconData icon;
  final Color accent;
  final double inflow;
  final double outflow;
  final int txnCount;
  final List<Txn> transactions;

  const _SourceStat({
    required this.key,
    required this.title,
    this.cardMask,
    required this.icon,
    required this.accent,
    required this.inflow,
    required this.outflow,
    required this.txnCount,
    required this.transactions,
  });

  double get net => inflow - outflow;
}

class _ReportsPageState extends State<ReportsPage> {
  _Range _range = _Range.thisMonth;
  _ReportTab _tab = _ReportTab.stats;
  int _periodOffset = 0;
  DateTime? _customFrom;
  DateTime? _customTo;
  // Default to "All" so a user who only tracks personal finances does not
  // land on an empty report with no explanation. The scope chips below let
  // the user narrow it down as needed.
  TxnScope? _scope;
  int? _chartModeOverride; // 0 = daily, 1 = weekly, 2 = monthly
  _CategoryFilter _categoryFilter = _CategoryFilter.all;
  bool _busy = false;
  bool _showAllDebtors = false;

  // Full-ledger aggregates (chart series, category and source stats,
  // insights) memoised per period/scope/tab. Cleared whenever the
  // repository notifies, so a local toggle (debtors, chart chip) reuses
  // them instead of re-walking every transaction.
  AppRepository? _memoRepo;
  final Map<String, Object?> _memo = {};

  void _clearMemo() => _memo.clear();

  T _memoized<T>(String key, T Function() compute) {
    if (_memo.containsKey(key)) return _memo[key] as T;
    // Paging through many periods must not grow the memo forever.
    if (_memo.length >= 48) _memo.clear();
    final value = compute();
    _memo[key] = value;
    return value;
  }

  String _memoKey(String what, DateTime from, DateTime to, TxnScope? scope) =>
      '$what|${from.millisecondsSinceEpoch}|${to.millisecondsSinceEpoch}|'
      '${scope?.name ?? '-'}';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repo = Provider.of<AppRepository>(context, listen: false);
    if (!identical(repo, _memoRepo)) {
      _memoRepo?.removeListener(_clearMemo);
      _memoRepo = repo..addListener(_clearMemo);
      _memo.clear();
    }
  }

  @override
  void dispose() {
    _memoRepo?.removeListener(_clearMemo);
    super.dispose();
  }

  int get _effectiveChartMode {
    if (_chartModeOverride != null) return _chartModeOverride!;
    return switch (_range) {
      _Range.daily => 0,
      _Range.weekly => 1,
      _Range.thisMonth || _Range.lastMonth => 0,
      _ => 2,
    };
  }

  bool get _canStepPeriod =>
      _range == _Range.daily ||
      _range == _Range.weekly ||
      _range == _Range.thisMonth;

  (DateTime, DateTime) _bounds(AppRepository repo) {
    final now = DateTime.now();
    switch (_range) {
      case _Range.daily:
        final d = J.addDays(now, _periodOffset);
        return (J.startOfDay(d), J.endOfDay(d));
      case _Range.weekly:
        final end = J.addDays(now, _periodOffset * 7);
        final start = J.addDays(end, -6);
        return (J.startOfDay(start), J.endOfDay(end));
      case _Range.thisMonth:
        final m = J.addMonths(now, _periodOffset);
        return (J.startOfMonth(m), J.endOfMonth(m));
      case _Range.lastMonth:
        final m = J.addMonths(now, -1);
        return (J.startOfMonth(m), J.endOfMonth(m));
      case _Range.threeMonths:
        return (J.startOfMonth(J.addMonths(now, -2)), J.endOfMonth(now));
      case _Range.sixMonths:
        return (J.startOfMonth(J.addMonths(now, -5)), J.endOfMonth(now));
      case _Range.thisYear:
        return (J.startOfYear(now), J.endOfMonth(now));
      case _Range.custom:
        final from = _customFrom ?? J.startOfMonth(now);
        final to = _customTo ?? J.endOfDay(now);
        if (to.isBefore(from)) {
          return (J.startOfDay(to), J.endOfDay(from));
        }
        return (J.startOfDay(from), J.endOfDay(to));
      case _Range.all:
        if (repo.transactions.isEmpty) {
          return (J.startOfMonth(now), J.endOfMonth(now));
        }
        // `repo.transactions` is sorted descending by `date`, so `.last.date`
        // is the earliest recorded date in O(1).
        final first = repo.transactions.last.date;
        return (J.dateOnly(first), J.endOfMonth(now));
    }
  }

  (DateTime, DateTime)? _previousBounds(DateTime from, DateTime to) {
    if (_range == _Range.all) return null;
    final days = J.daysBetween(from, to).clamp(1, 3660);
    final prevTo = J.endOfDay(J.addDays(from, -1));
    final prevFrom = J.startOfDay(J.addDays(prevTo, -(days - 1)));
    return (prevFrom, prevTo);
  }

  /// Expense and income category stats in a single ledger pass.
  ({List<_CategoryStat> expense, List<_CategoryStat> income})
  _computeCategoryStats(
    AppRepository repo, {
    required DateTime from,
    required DateTime to,
    required TxnScope? scope,
  }) {
    final byId = {for (final c in repo.categories) c.id: c};
    final parentsWithChildren = {
      for (final c in repo.categories)
        if (c.parentId != null) c.parentId!,
    };
    final acc = {
      TxnKind.expense: _CategoryAccumulator(),
      TxnKind.income: _CategoryAccumulator(),
    };

    for (final t in Ledger.filter(
      repo.transactions,
      from: from,
      to: to,
      scope: scope,
    )) {
      final TxnKind kind;
      if (Ledger.isRecognizedIncome(t)) {
        kind = TxnKind.income;
      } else if (Ledger.isRecordedExpense(t)) {
        kind = TxnKind.expense;
      } else {
        continue;
      }
      final a = acc[kind]!;

      final rawCat = t.categoryId == null ? null : byId[t.categoryId!];
      final parentCat = rawCat?.parentId == null
          ? null
          : byId[rawCat!.parentId!];
      final rootCat = parentCat ?? rawCat;
      final rootKey = rootCat?.id ?? '__uncategorized_${kind.name}';
      final rootName = rootCat?.name ?? 'Uncategorized';
      final v = Ledger.base(t);

      a.amounts[rootKey] = (a.amounts[rootKey] ?? 0) + v;
      a.counts[rootKey] = (a.counts[rootKey] ?? 0) + 1;
      a.names[rootKey] = rootName;
      (a.txnsByCat[rootKey] ??= <Txn>[]).add(t);

      if (parentCat != null && rawCat != null) {
        final map = a.subcats[rootKey] ??= <String, double>{};
        map[rawCat.name] = (map[rawCat.name] ?? 0) + v;
      } else if (rootCat != null && parentsWithChildren.contains(rootCat.id)) {
        final map = a.subcats[rootKey] ??= <String, double>{};
        final generalLabel = 'General ({name})'.trArgs({
          'name': rootCat.name.tr,
        });
        map[generalLabel] = (map[generalLabel] ?? 0) + v;
      }
    }

    List<_CategoryStat> build(TxnKind kind) {
      final a = acc[kind]!;
      return <_CategoryStat>[
        for (final entry in a.amounts.entries)
          _CategoryStat(
            id: entry.key,
            name: a.names[entry.key] ?? 'Uncategorized',
            kind: kind,
            amount: entry.value,
            txnCount: a.counts[entry.key] ?? 0,
            subcategories: a.subcats[entry.key] ?? const {},
            transactions: (a.txnsByCat[entry.key] ?? const <Txn>[])
              ..sort((x, y) => y.date.compareTo(x.date)),
          ),
      ]..sort((x, y) => y.amount.compareTo(x.amount));
    }

    return (expense: build(TxnKind.expense), income: build(TxnKind.income));
  }

  static final RegExp _cardMaskRe = RegExp(
    r'(\d{4}[*•xX\-]+\d{4}|\d{4}\s*\d{4})',
  );

  List<_SourceStat> _computeSourceStats(
    AppRepository repo, {
    required DateTime from,
    required DateTime to,
    required TxnScope? scope,
  }) {
    final smsByTxnId = <String, SmsHistoryEntry>{
      for (final h in repo.smsHistory)
        if (h.transactionId != null && h.transactionId!.isNotEmpty)
          h.transactionId!: h,
    };

    final inflows = <String, double>{};
    final outflows = <String, double>{};
    final titles = <String, String>{};
    final masks = <String, String>{};
    final icons = <String, IconData>{};
    final accents = <String, Color>{};
    final txnsByKey = <String, List<Txn>>{};

    (String key, String title, IconData icon, Color accent) detectBank(Txn t) {
      final sms = smsByTxnId[t.id];
      if (sms?.bankName != null && sms!.bankName!.trim().isNotEmpty) {
        final b = sms.bankName!.trim();
        return (
          'bank:$b',
          b.tr,
          Icons.account_balance_rounded,
          SemanticColors.of(context).receivable,
        );
      }
      final noteLower = t.note.toLowerCase();
      if (noteMentionsBluBank(noteLower)) {
        return (
          'bank:Blu Bank',
          'Blu Bank'.tr,
          Icons.account_balance_rounded,
          SemanticColors.of(context).info,
        );
      }
      for (final rule in repo.activeSmsRules) {
        final faName = rule.bankName.tr.toLowerCase();
        final enName = rule.bankName.toLowerCase();
        if (noteLower.contains(faName) ||
            noteLower.contains(enName) ||
            rule.bodyHints.any((h) => noteLower.contains(h.toLowerCase()))) {
          return (
            'bank:${rule.id}',
            rule.bankName.tr,
            Icons.account_balance_rounded,
            SemanticColors.of(context).receivable,
          );
        }
      }
      if (t.credit) {
        return (
          'source:credit',
          'Customer credit accounts'.tr,
          Icons.switch_account_rounded,
          SemanticColors.of(context).payable,
        );
      }
      return (
        'source:cash',
        'Cash and wallet'.tr,
        Icons.account_balance_wallet_rounded,
        SemanticColors.of(context).primary,
      );
    }

    for (final t in Ledger.filter(
      repo.transactions,
      from: from,
      to: to,
      scope: scope,
    )) {
      // Cash movements only: counting a credit sale and its later
      // collection (or a credit expense and its settlement) double-counts
      // one payment in the source totals.
      final isIn = Ledger.isRecognizedIncome(t);
      final isOut = Ledger.isChartedExpense(t);
      if (!isIn && !isOut) continue;

      final (key, title, icon, accent) = detectBank(t);
      final v = Ledger.base(t);
      titles[key] = title;
      icons[key] = icon;
      accents[key] = accent;
      if (isIn) {
        inflows[key] = (inflows[key] ?? 0) + v;
      } else {
        outflows[key] = (outflows[key] ?? 0) + v;
      }
      (txnsByKey[key] ??= <Txn>[]).add(t);

      if (!masks.containsKey(key)) {
        final match = _cardMaskRe.firstMatch(t.note);
        if (match != null) {
          masks[key] = match.group(0)!;
        }
      }
    }

    final allKeys = {...inflows.keys, ...outflows.keys};
    final out = <_SourceStat>[
      for (final k in allKeys)
        _SourceStat(
          key: k,
          title: titles[k] ?? k,
          cardMask: masks[k],
          icon: icons[k] ?? Icons.account_balance_rounded,
          accent: accents[k] ?? SemanticColors.of(context).primary,
          inflow: inflows[k] ?? 0,
          outflow: outflows[k] ?? 0,
          txnCount: txnsByKey[k]?.length ?? 0,
          transactions: (txnsByKey[k] ?? const <Txn>[])
            ..sort((a, b) => b.date.compareTo(a.date)),
        ),
    ]..sort((a, b) => (b.inflow + b.outflow).compareTo(a.inflow + a.outflow));
    return out;
  }

  Future<void> _pickCustomDateRange(
    BuildContext context,
    DateTime currentFrom,
    DateTime currentTo,
  ) async {
    var tempFrom = _customFrom ?? currentFrom;
    var tempTo = _customTo ?? currentTo;

    final applied = await showLedgerSheet<bool>(
      context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final onSurface = Theme.of(ctx).colorScheme.onSurface;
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
                        child: _dateBox(
                          ctx,
                          label: 'From date'.tr,
                          date: tempFrom,
                          onSurface: onSurface,
                          onTap: () async {
                            final picked = await showJalaliPicker(
                              ctx,
                              initial: tempFrom,
                            );
                            if (picked != null) {
                              setSheetState(() => tempFrom = picked);
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _dateBox(
                          ctx,
                          label: 'To date'.tr,
                          date: tempTo,
                          onSurface: onSurface,
                          onTap: () async {
                            final picked = await showJalaliPicker(
                              ctx,
                              initial: tempTo,
                            );
                            if (picked != null) {
                              setSheetState(() => tempTo = picked);
                            }
                          },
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
        _customFrom = tempFrom;
        _customTo = tempTo;
        _range = _Range.custom;
        _periodOffset = 0;
        _chartModeOverride = null;
      });
    }
  }

  Widget _dateBox(
    BuildContext context, {
    required String label,
    required DateTime date,
    required Color onSurface,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.22)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: SemanticColors.of(context).muted,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.calendar_today_rounded,
                  size: 14,
                  color: SemanticColors.of(context).primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    J.d(date),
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
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final (from, to) = _bounds(repo);
    final scope = _scope;
    final scopedTxns = repo.scopeTxns(scope);
    final s = repo.summary(from: from, to: to, scope: scope);
    final prevRange = _tab == _ReportTab.stats
        ? _previousBounds(from, to)
        : null;
    final prevSummary = prevRange == null
        ? null
        : repo.summary(from: prevRange.$1, to: prevRange.$2, scope: scope);

    final daysSpan = J.daysBetween(from, to).clamp(1, 3660);
    final monthsSpan = _monthsBetween(from, to);

    // Only compute the chart series needed for the active tab & chart mode.
    final chartMode = _effectiveChartMode;
    final dailyChartDays = _range == _Range.daily
        ? 14
        : _range == _Range.weekly
        ? 7
        : daysSpan.clamp(7, 30);
    final dailyPoints = (_tab == _ReportTab.stats && chartMode == 0)
        ? _memoized(
            _memoKey('daily$dailyChartDays', from, to, scope),
            () => Ledger.dailySeries(
              scopedTxns,
              days: dailyChartDays,
              endDay: to,
              scope: scope,
            ),
          )
        : const <DayPoint>[];
    final weeklyChartWeeks =
        (_range == _Range.weekly ? 8 : (daysSpan / 7).ceil()).clamp(4, 12);
    final weeklyPoints = (_tab == _ReportTab.stats && chartMode == 1)
        ? _memoized(
            _memoKey('weekly$weeklyChartWeeks', from, to, scope),
            () => Ledger.weeklySeries(
              scopedTxns,
              weeks: weeklyChartWeeks,
              endDay: to,
              scope: scope,
            ),
          )
        : const <DayPoint>[];
    final monthlyMonths = math.max(monthsSpan, 6);
    final monthlyPoints = (_tab == _ReportTab.stats && chartMode == 2)
        ? _memoized(
            _memoKey('monthly$monthlyMonths', from, to, scope),
            () => Ledger.monthlySeries(
              scopedTxns,
              months: monthlyMonths,
              endMonth: to,
              scope: scope,
            ),
          )
        : const <MonthPoint>[];

    final categoryStats = _tab == _ReportTab.categories
        ? _memoized(
            _memoKey('categories', from, to, scope),
            () => _computeCategoryStats(repo, from: from, to: to, scope: scope),
          )
        : null;
    final expenseStats = categoryStats?.expense ?? const <_CategoryStat>[];
    final incomeStats = categoryStats?.income ?? const <_CategoryStat>[];

    // Memoised too: a fresh map literal on every build made the donut
    // chart treat each rebuild as new data and drop the selected slice.
    final expenseCatsMap = categoryStats == null
        ? const <String, double>{}
        : _memoized(
            _memoKey('expenseMap', from, to, scope),
            () => <String, double>{
              for (final c in expenseStats) c.name: c.amount,
            },
          );
    final incomeCatsMap = categoryStats == null
        ? const <String, double>{}
        : _memoized(
            _memoKey('incomeMap', from, to, scope),
            () => <String, double>{
              for (final c in incomeStats) c.name: c.amount,
            },
          );

    final top = _tab == _ReportTab.sources
        ? _memoized(
            _memoKey('top', from, to, scope),
            () => Ledger.topCustomers(
              repo.customers,
              scopedTxns,
              from: from,
              to: to,
              limit: 5,
              scope: scope,
            ),
          )
        : const <MapEntry<Customer, double>>[];
    final debtors = _tab == _ReportTab.sources
        ? repo.debtorsList()
        : const <MapEntry<Customer, double>>[];
    final margin = s.income > 0 ? s.profit / s.income : 0.0;

    return RefreshIndicator(
      onRefresh: () => repo.refreshAll(),
      color: SemanticColors.of(context).primary,
      child: ListView(
        controller: widget.controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, Insets.listBottom),
        children: [
          // 1. Three-Tab Report Switcher (Statistics | Categories | Sources & Balances)
          _buildReportTabBar(context),
          const SizedBox(height: 10),

          // 2. Compact filter: scope row, primary ranges, date line.
          CardBox(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (final opt in <TxnScope?>[
                      null,
                      TxnScope.personal,
                      TxnScope.business,
                    ]) ...[
                      Expanded(
                        child: AppChoiceChip(
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              opt == null ? 'All'.tr : opt.label,
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          showCheckmark: false,
                          selected: _scope == opt,
                          onSelected: (_) => setState(() => _scope = opt),
                        ),
                      ),
                      if (opt != TxnScope.business) const SizedBox(width: 6),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                // Two rows of three: six ranges in one row shrank
                // every label to illegibility on the phone.
                Row(
                  children: [
                    for (final r in const [
                      _Range.daily,
                      _Range.weekly,
                      _Range.thisMonth,
                    ]) ...[
                      Expanded(
                        child: AppChoiceChip(
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _rangeLabel(r).tr,
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: FontSizes.caption,
                              ),
                            ),
                          ),
                          showCheckmark: false,
                          selected: _range == r,
                          onSelected: (_) => setState(() {
                            _range = r;
                            _periodOffset = 0;
                            _chartModeOverride = null;
                          }),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    for (final r in const [
                      _Range.lastMonth,
                      _Range.all,
                    ]) ...[
                      Expanded(
                        child: AppChoiceChip(
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _rangeLabel(r).tr,
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: FontSizes.caption,
                              ),
                            ),
                          ),
                          showCheckmark: false,
                          selected: _range == r,
                          onSelected: (_) => setState(() {
                            _range = r;
                            _periodOffset = 0;
                            _chartModeOverride = null;
                          }),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: AppChoiceChip(
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'More'.tr,
                            maxLines: 1,
                            softWrap: false,
                            style: const TextStyle(
                              fontSize: FontSizes.caption,
                            ),
                          ),
                        ),
                        showCheckmark: false,
                        selected: const [
                          _Range.threeMonths,
                          _Range.sixMonths,
                          _Range.thisYear,
                          _Range.custom,
                        ].contains(_range),
                        onSelected: (_) =>
                            _pickMoreRanges(context, from, to),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _buildPeriodNavigator(context, from, to),
              ],
            ),
          ),
          const SizedBox(height: 12),

          if (s.txnCount == 0 && _tab != _ReportTab.sources)
            const Padding(
              padding: EdgeInsets.only(top: 48),
              child: EmptyState(
                icon: Icons.bar_chart_rounded,
                title: 'No data in this period',
                text: 'No transactions in this period. Record one or choose another period.',
              ),
            )
          // Tab 0: Statistics & Trend
          else if (_tab == _ReportTab.stats) ...[
            SectionTitle(
              'Income and expense report',
              icon: Icons.analytics_outlined,
            ),
            _buildIncomeExpenseSummaryCard(
              context,
              repo: repo,
              summary: s,
              prevSummary: prevSummary,
              margin: margin,
              scope: scope,
            ),
            SectionTitle(
              'Income and expense chart',
              icon: Icons.bar_chart_rounded,
            ),
            _buildTrendChartCard(
              context,
              dailyPoints: dailyPoints,
              weeklyPoints: weeklyPoints,
              monthlyPoints: monthlyPoints,
            ),
            SectionTitle(
              'At a glance',
              icon: Icons.auto_graph_rounded,
            ),
            _buildSpecialistInsightsSection(
              context,
              repo: repo,
              from: from,
              to: to,
              scope: scope,
              summary: s,
              daysSpan: daysSpan,
            ),
            const SectionTitle('Export', icon: Icons.ios_share_rounded),
            _buildExportCard(context, repo, from, to),
          ]
          // Tab 1: Categories & Subcategories Breakdown
          else if (_tab == _ReportTab.categories) ...[
            SectionTitle(
              'Category income and expense report',
              icon: Icons.donut_large_rounded,
            ),
            _buildDualCategoryDonutCard(
              context,
              expenseData: expenseCatsMap,
              incomeData: incomeCatsMap,
              totalExpense: s.expense,
              totalIncome: s.income,
            ),
            const SizedBox(height: 10),
            _buildCategoryBreakdownSection(
              context,
              repo: repo,
              expenseStats: expenseStats,
              incomeStats: incomeStats,
              totalExpense: s.expense,
              totalIncome: s.income,
            ),
          ]
          // Tab 2: Sources (Banks) & Account Balances
          else ...[
            SectionTitle(
              'Bank and payment sources',
              icon: Icons.account_balance_rounded,
            ),
            _buildSourcesSection(
              context,
              repo: repo,
              from: from,
              to: to,
              scope: scope,
            ),
            SectionTitle(
              'Balances report',
              icon: Icons.account_balance_wallet_outlined,
            ),
            _buildBalancesReportCard(
              context,
              repo: repo,
              summary: s,
              scope: scope,
            ),
            if (top.isNotEmpty) ...[
              const SectionTitle(
                'Top customers this period',
                icon: Icons.emoji_events_outlined,
              ),
              CardBox(
                child: Column(
                  children: [
                    for (var i = 0; i < top.length; i++)
                      InfoRow(
                        '{rank}. {customer}'.trArgs({
                          'rank': i + 1,
                          'customer': top[i].key.name,
                        }),
                        Tooltip(
                          message: Money.text(top[i].value),
                          child: Semantics(
                            label: Money.text(top[i].value),
                            child: ExcludeSemantics(
                              child: MoneyText(top[i].value, compact: true),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (scope != TxnScope.personal) ...[
              const SectionTitle('Debtors', icon: Icons.people_outline_rounded),
              if (debtors.isEmpty)
                _emptyCard(
                  context,
                  Icons.check_circle_outline_rounded,
                  'All accounts are settled',
                )
              else
                Column(
                  children: [
                    for (final e in (_showAllDebtors ? debtors : debtors.take(5)))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: CardBox(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  CustomerDetailPage(customer: e.key),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  e.key.name.tr,
                                  style: const TextStyle(
                                    fontSize: FontSizes.body,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              Tooltip(
                                message: Money.text(e.value),
                                child: Semantics(
                                  label: Money.text(e.value),
                                  child: ExcludeSemantics(
                                    child: MoneyText(
                                      e.value,
                                      compact: true,
                                      style: TextStyle(
                                        fontSize: FontSizes.body,
                                        fontWeight: FontWeight.w700,
                                        color: SemanticColors.of(
                                          context,
                                        ).debtor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (debtors.length > 5)
                      TextButton.icon(
                        key: const ValueKey('debtors_show_all'),
                        onPressed: () => setState(
                          () => _showAllDebtors = !_showAllDebtors,
                        ),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        icon: Icon(
                          _showAllDebtors
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 18,
                        ),
                        label: Text(
                          (_showAllDebtors ? 'Show less' : 'Show all').tr,
                        ),
                      ),
                  ],
                ),
            ],
          ],
        ],
      ),
    );
  }

  void _pickMoreRanges(BuildContext context, DateTime from, DateTime to) {
    showLedgerSheet<void>(
      context,
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: Theme.of(ctx).cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
        ),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final r in const [
                  _Range.threeMonths,
                  _Range.sixMonths,
                  _Range.thisYear,
                  _Range.custom,
                ])
                  AppChoiceChip(
                    label: Text(
                      _rangeLabel(r).tr,
                      style: const TextStyle(fontSize: FontSizes.caption),
                    ),
                    showCheckmark: false,
                    selected: _range == r,
                    onSelected: (_) {
                      Navigator.pop(ctx);
                      if (r == _Range.custom) {
                        _pickCustomDateRange(context, from, to);
                      } else {
                        setState(() {
                          _range = r;
                          _periodOffset = 0;
                          _chartModeOverride = null;
                        });
                      }
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// One empty treatment for every report section: icon + caption
  /// in a card (the full-page EmptyState is for whole tabs only).
  Widget _emptyCard(BuildContext context, IconData icon, String title) =>
      CardBox(
        child: Row(
          children: [
            Icon(icon, size: 19, color: SemanticColors.of(context).muted),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title.tr,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: SemanticColors.of(context).muted,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _buildReportTabBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <(_ReportTab, String, IconData)>[
      (_ReportTab.stats, 'Statistics'.tr, Icons.bar_chart_rounded),
      (_ReportTab.categories, 'Categories'.tr, Icons.donut_large_rounded),
      (
        _ReportTab.sources,
        'Sources & balances'.tr,
        Icons.account_balance_rounded,
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.onSurface.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          for (final (tab, label, icon) in items)
            Expanded(
              // A segment, not just a tap target: screen readers hear the
              // label and whether this tab is the selected one.
              child: Semantics(
                button: true,
                selected: _tab == tab,
                label: label,
                onTap: () => setState(() => _tab = tab),
                child: ExcludeSemantics(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _tab = tab),
                    child: AnimatedContainer(
                      duration: Motion.adaptive(
                        context,
                        const Duration(milliseconds: 180),
                      ),
                      curve: Curves.easeOutCubic,
                      constraints: const BoxConstraints(
                        minHeight: Taps.minHeight,
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: _tab == tab
                            ? Theme.of(context).cardColor
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10.5),
                        border: Border.all(
                          color: _tab == tab
                              ? SemanticColors.of(context).primary.withValues(alpha: 0.42)
                              : Colors.transparent,
                        ),
                        boxShadow: _tab == tab
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : const [],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            icon,
                            size: 15,
                            color: _tab == tab
                                ? SemanticColors.of(context).primary
                                : SemanticColors.of(context).muted,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: _tab == tab
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: _tab == tab
                                    ? SemanticColors.of(context).primary
                                    : SemanticColors.of(context).muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPeriodNavigator(
    BuildContext context,
    DateTime from,
    DateTime to,
  ) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final scheme = Theme.of(context).colorScheme;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final isMonthly = _range == _Range.thisMonth || _range == _Range.lastMonth;
    final String primaryTitle;
    final String? secondarySub;
    if (isMonthly) {
      primaryTitle = J.mLabel(from);
      secondarySub = '${J.dShort(from)} - ${J.dShort(to)}';
    } else if (_range == _Range.daily) {
      primaryTitle = J.dFull(from);
      secondarySub = null;
    } else if (_range == _Range.weekly) {
      primaryTitle = '${J.dShort(from)} - ${J.dLong(to)}';
      secondarySub = null;
    } else {
      primaryTitle = '${J.dLong(from)} - ${J.dLong(to)}';
      secondarySub = null;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.16)),
      ),
      child: Row(
        children: [
          if (_canStepPeriod)
            IconButton(
              padding: EdgeInsets.zero,
              tooltip: 'Previous period'.tr,
              icon: Icon(
                isRtl
                    ? Icons.chevron_right_rounded
                    : Icons.chevron_left_rounded,
                textDirection: TextDirection.ltr,
                size: 20,
              ),
              onPressed: () => setState(() => _periodOffset -= 1),
            ),
          Expanded(
            child: InkWell(
              onTap: () => _pickCustomDateRange(context, from, to),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.calendar_month_rounded,
                      size: 15,
                      color: SemanticColors.of(context).primary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          secondarySub == null
                              ? primaryTitle
                              : '$primaryTitle ($secondarySub)',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                            color: onSurface.withValues(alpha: 0.90),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_periodOffset != 0)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => _periodOffset = 0),
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: Taps.icon,
                    minHeight: Taps.minHeight,
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(Radii.chip),
                  ),
                  child: Text(
                    // Back-to-current label names the mode it resets.
                    (_range == _Range.weekly
                            ? 'This week'
                            : _range == _Range.thisMonth
                            ? 'This month'
                            : 'Today')
                        .tr,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      fontWeight: FontWeight.w700,
                      color: SemanticColors.of(context).primary,
                    ),
                  ),
                ),
              ),
            ),
          if (_canStepPeriod)
            IconButton(
              padding: EdgeInsets.zero,
              tooltip: 'Next period'.tr,
              icon: Icon(
                isRtl
                    ? Icons.chevron_left_rounded
                    : Icons.chevron_right_rounded,
                textDirection: TextDirection.ltr,
                size: 20,
              ),
              onPressed: _periodOffset < 0
                  ? () => setState(() => _periodOffset += 1)
                  : null,
            ),
        ],
      ),
    );
  }

  Widget _buildIncomeExpenseSummaryCard(
    BuildContext context, {
    required AppRepository repo,
    required Summary summary,
    required Summary? prevSummary,
    required double margin,
    required TxnScope? scope,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final totalFlow = summary.income + summary.expensePaid;
    final incomeShare = totalFlow > 0
        ? (summary.income / totalFlow).clamp(0.0, 1.0)
        : 0.5;
    final isDeficit = summary.profit < 0;
    final heroColor = isDeficit
        ? SemanticColors.of(context).expense
        : SemanticColors.of(context).revenue;
    final (healthLabel, healthColor) =
        summary.income <= 0 && summary.expensePaid <= 0
        ? ('Balanced', SemanticColors.of(context).muted)
        : isDeficit
        ? ('Deficit', SemanticColors.of(context).expense)
        : margin >= 0.25
        ? ('Healthy savings', SemanticColors.of(context).revenue)
        : margin >= 0.10
        ? ('Balanced', SemanticColors.of(context).receivable)
        : ('High spending', SemanticColors.of(context).warning);

    return CardBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Hero: one clear سود/کسری number; full amount in semantics.
          Semantics(
            label:
                '${(isDeficit ? 'Deficit' : 'Net profit (cash)').tr}: ${Money.text(summary.profit)}',
            child: ExcludeSemantics(
              child: Column(
                children: [
                  Text(
                    (isDeficit ? 'Deficit' : 'Net profit (cash)').tr,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      fontWeight: FontWeight.w700,
                      color: SemanticColors.of(context).muted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      Money.text(summary.profit, compact: true),
                      key: const ValueKey('reports_hero_profit'),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: FontSizes.display,
                        fontWeight: FontWeight.w700,
                        color: heroColor,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.center,
                    children: [
                      Text(
                        '${'Profit margin'.tr} ${Fmt.percent(margin)}',
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: onSurface.withValues(alpha: 0.72),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: healthColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          healthLabel.tr,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            fontWeight: FontWeight.w700,
                            color: healthColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _kvWithDelta(
                  context,
                  label: 'Income received',
                  value: Money.text(summary.income, compact: true),
                  fullValue: Money.text(summary.income),
                  color: SemanticColors.of(context).revenue,
                  current: summary.income,
                  previous: prevSummary?.income,
                  positiveIsGood: true,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _kvWithDelta(
                  context,
                  label: 'Expenses paid',
                  value: Money.text(summary.expensePaid, compact: true),
                  fullValue: Money.text(summary.expensePaid),
                  color: SemanticColors.of(context).expense,
                  current: summary.expensePaid,
                  previous: prevSummary?.expensePaid,
                  positiveIsGood: false,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 5,
              child: Row(
                children: [
                  Expanded(
                    flex: math.max(1, (incomeShare * 100).round()),
                    child: Container(color: SemanticColors.of(context).revenue),
                  ),
                  const SizedBox(width: 2),
                  Expanded(
                    flex: math.max(1, ((1 - incomeShare) * 100).round()),
                    child: Container(color: SemanticColors.of(context).expense),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _kv(
                  context,
                  'Sales recorded (incl. credit)',
                  Money.text(summary.sales, compact: true),
                  SemanticColors.of(context).receivable,
                  fullValue: Money.text(summary.sales),
                ),
              ),
              Expanded(
                child: _kv(
                  context,
                  'Expenses recorded (incl. credit)',
                  Money.text(summary.expense, compact: true),
                  SemanticColors.of(context).warning,
                  fullValue: Money.text(summary.expense),
                ),
              ),
            ],
          ),
          if (summary.refunds > 0.5) ...[
            const SizedBox(height: 10),
            _kv(
              context,
              'Cash refunds',
              Money.text(summary.refunds, compact: true),
              SemanticColors.of(context).warning,
              fullValue: Money.text(summary.refunds),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTrendChartCard(
    BuildContext context, {
    required List<DayPoint> dailyPoints,
    required List<DayPoint> weeklyPoints,
    required List<MonthPoint> monthlyPoints,
  }) {
    final mode = _effectiveChartMode;
    final onSurface = Theme.of(context).colorScheme.onSurface;

    return CardBox(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSegmented<int>(
            segments: [
              ButtonSegment(value: 0, label: Text('Daily'.tr)),
              ButtonSegment(value: 1, label: Text('Weekly'.tr)),
              ButtonSegment(value: 2, label: Text('Monthly'.tr)),
            ],
            selected: {mode},
            showSelectedIcon: false,
            onSelectionChanged: (s) =>
                setState(() => _chartModeOverride = s.first),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _chartLegendDot(
                SemanticColors.of(context).revenue,
                'Income'.tr,
                onSurface,
              ),
              const SizedBox(width: 16),
              _chartLegendDot(
                SemanticColors.of(context).expense,
                'Expense'.tr,
                onSurface,
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (mode == 0)
            PeriodBarChart(
              points: dailyPoints,
              height: 190,
              labelOf: (p) => Fmt.number(J.of(p.day).day),
            )
          else if (mode == 1)
            PeriodBarChart(
              points: weeklyPoints,
              height: 190,
              labelOf: (p) {
                final j = J.of(p.day);
                return '${Fmt.number(j.day)}/${Fmt.number(j.month)}';
              },
            )
          else
            SizedBox(
              height: 190,
              child: MonthlyBarChart(points: monthlyPoints),
            ),
        ],
      ),
    );
  }

  Widget _chartLegendDot(Color color, String label, Color onSurface) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: FontSizes.caption,
            fontWeight: FontWeight.w600,
            color: onSurface.withValues(alpha: 0.75),
          ),
        ),
      ],
    );
  }

  Widget _buildDualCategoryDonutCard(
    BuildContext context, {
    required Map<String, double> expenseData,
    required Map<String, double> incomeData,
    required double totalExpense,
    required double totalIncome,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 340;
        final expenseChart = _MiniCategoryDonutCard(
          title: 'Total expense'.tr,
          total: totalExpense,
          accentColor: SemanticColors.of(context).expense,
          data: expenseData,
          palette: _expensePalette,
        );
        final incomeChart = _MiniCategoryDonutCard(
          title: 'Total income'.tr,
          total: totalIncome,
          accentColor: SemanticColors.of(context).revenue,
          data: incomeData,
          palette: _incomePalette,
        );

        if (isNarrow) {
          return Column(
            children: [expenseChart, const SizedBox(height: 10), incomeChart],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: expenseChart),
            const SizedBox(width: 10),
            Expanded(child: incomeChart),
          ],
        );
      },
    );
  }

  Widget _buildCategoryBreakdownSection(
    BuildContext context, {
    required AppRepository repo,
    required List<_CategoryStat> expenseStats,
    required List<_CategoryStat> incomeStats,
    required double totalExpense,
    required double totalIncome,
  }) {
    final budgetsByCat = {
      for (final b in repo.budgets.where((b) => b.enabled)) b.categoryId: b,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSegmented<_CategoryFilter>(
          segments: [
            ButtonSegment(
              value: _CategoryFilter.all,
              label: Text('All categories'.tr),
            ),
            ButtonSegment(
              value: _CategoryFilter.expense,
              label: Text('Expense categories'.tr),
            ),
            ButtonSegment(
              value: _CategoryFilter.income,
              label: Text('Income categories'.tr),
            ),
          ],
          selected: {_categoryFilter},
          showSelectedIcon: false,
          onSelectionChanged: (s) => setState(() => _categoryFilter = s.first),
        ),
        const SizedBox(height: 6),
        Text(
          'Tap any category to inspect its subcategories and transactions'.tr,
          style: TextStyle(
            fontSize: FontSizes.caption,
            color: SemanticColors.of(context).muted,
          ),
        ),
        const SizedBox(height: 8),

        if (_categoryFilter != _CategoryFilter.income) ...[
          if (expenseStats.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _emptyCard(
                context,
                Icons.trending_down_rounded,
                'No expense categories in this period',
              ),
            )
          else ...[
            if (_categoryFilter == _CategoryFilter.all)
              Padding(
                padding: const EdgeInsets.only(bottom: 6, top: 2),
                child: Text(
                  'Expenses by category'.tr,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            for (var i = 0; i < expenseStats.length; i++)
              _buildCategoryStatCard(
                context,
                repo: repo,
                stat: expenseStats[i],
                totalOfKind: totalExpense,
                color: SemanticColors.of(context).expense,
                budget: budgetsByCat[expenseStats[i].id],
              ),
          ],
        ],

        if (_categoryFilter != _CategoryFilter.expense) ...[
          if (incomeStats.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _emptyCard(
                context,
                Icons.trending_up_rounded,
                'No income categories in this period',
              ),
            )
          else ...[
            if (_categoryFilter == _CategoryFilter.all)
              Padding(
                padding: const EdgeInsets.only(bottom: 6, top: 6),
                child: Text(
                  'Income sources'.tr,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            for (var i = 0; i < incomeStats.length; i++)
              _buildCategoryStatCard(
                context,
                repo: repo,
                stat: incomeStats[i],
                totalOfKind: totalIncome,
                color: SemanticColors.of(context).revenue,
                budget: null,
              ),
          ],
        ],
      ],
    );
  }

  // Same approved palette as the dashboard donut.
  List<Color> get _expensePalette => DonutColors.palette;

  List<Color> get _incomePalette => DonutColors.palette;

  Widget _buildCategoryStatCard(
    BuildContext context, {
    required AppRepository repo,
    required _CategoryStat stat,
    required double totalOfKind,
    required Color color,
    required Budget? budget,
  }) {
    final share = totalOfKind > 0
        ? (stat.amount / totalOfKind).clamp(0.0, 1.0)
        : 0.0;
    final subEntries = stat.subcategories.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final countText = '{count} txns'.trArgs({
      'count': Fmt.number(stat.txnCount),
    });
    final subCountText = subEntries.isNotEmpty
        ? ' • ${'Subcategories count: {count}'.trArgs({'count': Fmt.number(subEntries.length)})}'
        : '';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: CardBox(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        onTap: () => _showCategoryTransactionsSheet(
          context,
          repo: repo,
          title: stat.name.tr,
          total: stat.amount,
          color: color,
          subEntries: subEntries,
          transactions: stat.transactions,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    stat.kind == TxnKind.income
                        ? Icons.trending_up_rounded
                        : Icons.trending_down_rounded,
                    size: 18,
                    color: color,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        stat.name.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$countText$subCountText',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w600,
                          color: SemanticColors.of(context).muted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Tooltip(
                      message: Money.text(stat.amount),
                      child: Semantics(
                        label: Money.text(stat.amount),
                        child: ExcludeSemantics(
                          child: Text(
                            Money.text(stat.amount, compact: true),
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: FontSizes.body,
                              fontWeight: FontWeight.w700,
                              color: color,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (totalOfKind > 0) ...[
                      const SizedBox(height: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          Fmt.percent(share),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: SemanticColors.of(context).muted,
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: share,
                minHeight: 3,
                backgroundColor: color.withValues(alpha: 0.12),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
            if (budget != null && budget.limit > 0) ...[
              const SizedBox(height: 6),
              Text(
                'Budget used: {used} of {limit}'.trArgs({
                  'used': Money.text(stat.amount, compact: true),
                  'limit': Money.text(budget.limit, compact: true),
                }),
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  fontWeight: FontWeight.w600,
                  color: stat.amount > budget.limit
                      ? SemanticColors.of(context).expense
                      : SemanticColors.of(context).muted,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSourcesSection(
    BuildContext context, {
    required AppRepository repo,
    required DateTime from,
    required DateTime to,
    required TxnScope? scope,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    // Source colours come from the theme, so the brightness is part of
    // the key.
    final sources = _memoized(
      _memoKey('sources${Theme.of(context).brightness.name}', from, to, scope),
      () => _computeSourceStats(repo, from: from, to: to, scope: scope),
    );

    if (sources.isEmpty) {
      return _emptyCard(
        context,
        Icons.account_balance_rounded,
        'No transactions recorded in this period',
      );
    }

    // One compact row per bank: دریافت / پرداخت / مانده as quiet text,
    // not three coloured boxes. Full amounts in semantics.
    return CardBox(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Column(
        children: [
          for (var i = 0; i < sources.length; i++) ...[
            if (i > 0) Divider(height: 1, color: Theme.of(context).dividerColor),
            InkWell(
              onTap: () => _showCategoryTransactionsSheet(
                context,
                repo: repo,
                title: sources[i].title,
                total: sources[i].net,
                color: sources[i].accent,
                subEntries: const [],
                transactions: sources[i].transactions,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Icon(sources[i].icon, size: 19, color: sources[i].accent),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              '${sources[i].title} • ${'{count} txns'.trArgs({'count': Fmt.number(sources[i].txnCount)})}',
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: FontSizes.body,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(height: 3),
                          Semantics(
                            label:
                                '${'Received'.tr} ${Money.text(sources[i].inflow)}, ${'Paid out'.tr} ${Money.text(sources[i].outflow)}, ${'Net balance'.tr} ${Money.text(sources[i].net)}',
                            child: ExcludeSemantics(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: Text.rich(
                                  TextSpan(
                                    style: TextStyle(
                                      fontSize: FontSizes.caption,
                                      fontWeight: FontWeight.w600,
                                      color: onSurface.withValues(alpha: 0.72),
                                    ),
                                    children: [
                                      TextSpan(text: '${'Received'.tr} '),
                                      TextSpan(
                                        text: Money.text(
                                          sources[i].inflow,
                                          compact: true,
                                        ),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: SemanticColors.of(
                                            context,
                                          ).revenue,
                                        ),
                                      ),
                                      const TextSpan(text: '  •  '),
                                      TextSpan(text: '${'Paid out'.tr} '),
                                      TextSpan(
                                        text: Money.text(
                                          sources[i].outflow,
                                          compact: true,
                                        ),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: SemanticColors.of(
                                            context,
                                          ).expense,
                                        ),
                                      ),
                                      const TextSpan(text: '  •  '),
                                      TextSpan(text: '${'Net balance'.tr} '),
                                      TextSpan(
                                        text: Money.text(
                                          sources[i].net,
                                          compact: true,
                                        ),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: sources[i].net >= 0
                                              ? SemanticColors.of(
                                                  context,
                                                ).revenue
                                              : SemanticColors.of(
                                                  context,
                                                ).expense,
                                        ),
                                      ),
                                    ],
                                  ),
                                  maxLines: 1,
                                  softWrap: false,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: SemanticColors.of(context).muted,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBalancesReportCard(
    BuildContext context, {
    required AppRepository repo,
    required Summary summary,
    required TxnScope? scope,
  }) {
    // Only what آمار does not already show: cash held, future-dated net,
    // debtor/creditor totals. Income/expense duplicates removed.
    final rows = <(String, double, IconData, Color)>[
      (
        scope == TxnScope.personal
            ? 'Net cash (this period)'.tr
            : 'Business cash balance (today)'.tr,
        scope == TxnScope.personal ? summary.netCash : repo.cashBalance,
        Icons.account_balance_rounded,
        SemanticColors.of(context).receivable,
      ),
      if (scope != TxnScope.personal && repo.futureNetCash.abs() > 0.5)
        (
          'Future-dated net cash (not included)'.tr,
          repo.futureNetCash,
          Icons.schedule_rounded,
          SemanticColors.of(context).muted,
        ),
      if (scope != TxnScope.personal) ...[
        (
          'Debtors'.tr,
          repo.totals.receivable,
          Icons.person_add_alt_1_rounded,
          SemanticColors.of(context).debtor,
        ),
        (
          'Creditors'.tr,
          repo.totals.payable,
          Icons.person_remove_alt_1_rounded,
          SemanticColors.of(context).payable,
        ),
      ],
    ];

    return CardBox(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: Theme.of(context).dividerColor),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Icon(rows[i].$3, size: 19, color: rows[i].$4),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        rows[i].$1,
                        maxLines: 1,
                        softWrap: false,
                        style: const TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: Money.text(rows[i].$2),
                    child: Semantics(
                      label: Money.text(rows[i].$2),
                      child: ExcludeSemantics(
                        child: MoneyText(
                          rows[i].$2,
                          compact: true,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                            color: rows[i].$4,
                          ),
                        ),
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

  Widget _buildExportCard(
    BuildContext context,
    AppRepository repo,
    DateTime from,
    DateTime to,
  ) {
    return CardBox(
      child: Column(
        children: [
          _exportTile(
            context,
            icon: Icons.picture_as_pdf_rounded,
            title: 'PDF report'.tr,
            subtitle: 'Full period report with charts and transactions'.tr,
            onTap: () => _exportPdf(repo, from, to),
          ),
          Divider(color: Theme.of(context).dividerColor),
          _exportTile(
            context,
            icon: Icons.table_chart_outlined,
            title: 'Export CSV (spreadsheet)'.tr,
            subtitle: 'Transactions for this period'.tr,
            onTap: () => _exportCsv(repo, from, to),
          ),
          Divider(color: Theme.of(context).dividerColor),
          _exportTile(
            context,
            icon: Icons.groups_outlined,
            title: 'Export customers CSV'.tr,
            subtitle: 'Name, contact, and balance',
            onTap: () => _exportCustomersCsv(repo),
          ),
        ],
      ),
    );
  }

  void _showCategoryTransactionsSheet(
    BuildContext context, {
    required AppRepository repo,
    required String title,
    required double total,
    required Color color,
    required List<MapEntry<String, double>> subEntries,
    required List<Txn> transactions,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    String? selectedSubKey;
    int directionFilter = 0; // 0 = All, 1 = Inflows, 2 = Outflows
    final hasInflows = transactions.any(
      (t) => t.kind == TxnKind.income || t.kind == TxnKind.receive,
    );
    final hasOutflows = transactions.any(
      (t) =>
          t.kind == TxnKind.expense ||
          t.kind == TxnKind.refund ||
          t.kind == TxnKind.payablePayment,
    );
    final showDirectionFilter = subEntries.isEmpty && hasInflows && hasOutflows;

    showLedgerSheet<void>(
      context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final filteredTxns = transactions.where((t) {
            if (selectedSubKey != null) {
              final rawCat = repo.categoryById(t.categoryId);
              if (rawCat != null && rawCat.parentId != null) {
                return rawCat.name == selectedSubKey;
              }
              return selectedSubKey!.startsWith('General (');
            }
            if (directionFilter == 1) {
              return t.kind == TxnKind.income || t.kind == TxnKind.receive;
            }
            if (directionFilter == 2) {
              return t.kind == TxnKind.expense ||
                  t.kind == TxnKind.refund ||
                  t.kind == TxnKind.payablePayment;
            }
            return true;
          }).toList();

          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.80,
            ),
            decoration: BoxDecoration(
              color: Theme.of(ctx).cardColor,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(Radii.sheet),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetHandle(),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: FontSizes.title,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerEnd,
                        child: Text(
                          Money.text(total),
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (showDirectionFilter) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      AppChoiceChip(
                        showCheckmark: false,
                        selected: directionFilter == 0,
                        onSelected: (_) =>
                            setSheetState(() => directionFilter = 0),
                        label: Text(
                          'All'.tr,
                          style: const TextStyle(fontSize: FontSizes.caption),
                        ),
                      ),
                      AppChoiceChip(
                        showCheckmark: false,
                        selected: directionFilter == 1,
                        onSelected: (_) =>
                            setSheetState(() => directionFilter = 1),
                        label: Text(
                          'Inflows'.tr,
                          style: const TextStyle(fontSize: FontSizes.caption),
                        ),
                      ),
                      AppChoiceChip(
                        showCheckmark: false,
                        selected: directionFilter == 2,
                        onSelected: (_) =>
                            setSheetState(() => directionFilter = 2),
                        label: Text(
                          'Outflows'.tr,
                          style: const TextStyle(fontSize: FontSizes.caption),
                        ),
                      ),
                    ],
                  ),
                ],
                if (subEntries.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Subcategories'.tr,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            fontWeight: FontWeight.w700,
                            color: onSurface.withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                      if (selectedSubKey != null)
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () =>
                              setSheetState(() => selectedSubKey = null),
                          child: Container(
                            constraints: const BoxConstraints(
                              minHeight: Taps.minHeight,
                            ),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            child: Text(
                              'All subcategories'.tr,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final sub in subEntries) ...[
                    Builder(
                      builder: (_) {
                        final subShare = total > 0
                            ? (sub.value / total).clamp(0.0, 1.0)
                            : 0.0;
                        final isSelected = selectedSubKey == sub.key;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(11),
                            onTap: () => setSheetState(() {
                              selectedSubKey = isSelected ? null : sub.key;
                            }),
                            child: Container(
                              constraints: const BoxConstraints(
                                minHeight: Taps.minHeight,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? color.withValues(alpha: 0.14)
                                    : color.withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                  color: isSelected
                                      ? color.withValues(alpha: 0.55)
                                      : color.withValues(alpha: 0.18),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          sub.key.tr,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: FontSizes.caption,
                                            fontWeight: isSelected
                                                ? FontWeight.w700
                                                : FontWeight.w700,
                                            color: onSurface.withValues(
                                              alpha: 0.9,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment:
                                              AlignmentDirectional.centerEnd,
                                          child: Text(
                                            '${Money.text(sub.value)} (${Fmt.percent(subShare)})',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              fontSize: FontSizes.caption,
                                              fontWeight: FontWeight.w700,
                                              color: color,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 5),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(99),
                                    child: LinearProgressIndicator(
                                      value: subShare,
                                      minHeight: 4.5,
                                      backgroundColor: color.withValues(
                                        alpha: 0.12,
                                      ),
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        color,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
                const SizedBox(height: 8),
                Divider(color: Theme.of(ctx).dividerColor),
                Flexible(
                  child: ListView.separated(
                    // Short lists hug their content; a long category
                    // fills the sheet's max height and stays lazy
                    // instead of laying out every row.
                    shrinkWrap: filteredTxns.length <= 12,
                    itemCount: filteredTxns.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: Theme.of(ctx).dividerColor),
                    itemBuilder: (_, index) {
                      final t = filteredTxns[index];
                      final catLabel = repo.categoryName(t.categoryId);
                      final hasNote = t.note.trim().isNotEmpty;
                      final noteText = hasNote ? t.note.trim().tr : '';
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => TransactionEditPage(existing: t),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 10,
                            horizontal: 4,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      catLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: FontSizes.body,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    if (hasNote && noteText != catLabel) ...[
                                      const SizedBox(height: 2),
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.notes_rounded,
                                            size: 12,
                                            color: color.withValues(alpha: 0.8),
                                          ),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                              noteText,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: FontSizes.caption,
                                                fontWeight: FontWeight.w600,
                                                color: onSurface.withValues(
                                                  alpha: 0.82,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                    const SizedBox(height: 2),
                                    Text(
                                      J.d(t.date),
                                      style: TextStyle(
                                        fontSize: FontSizes.caption,
                                        color: SemanticColors.of(ctx).muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: MoneyText(
                                    Ledger.base(t),
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: FontSizes.body,
                                      fontWeight: FontWeight.w700,
                                      color: color,
                                    ),
                                  ),
                                ),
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
          );
        },
      ),
    );
  }

  Widget _buildSpecialistInsightsSection(
    BuildContext context, {
    required AppRepository repo,
    required DateTime from,
    required DateTime to,
    required TxnScope? scope,
    required Summary summary,
    required int daysSpan,
  }) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final periodTxns = _memoized(
      _memoKey('periodTxns', from, to, scope),
      () => Ledger.filter(
        repo.transactions,
        from: from,
        to: to,
        scope: scope,
      ).toList(),
    );

    Txn? largestExpenseTxn;
    final weekdayExpense = List<double>.filled(7, 0);
    final weekdayIncome = List<double>.filled(7, 0);

    int iranianWeekdayIndex(DateTime d) {
      return (d.weekday + 1) % 7;
    }

    for (final t in periodTxns) {
      final v = Ledger.base(t);
      final wIdx = iranianWeekdayIndex(t.date);
      if (Ledger.isChartedExpense(t)) {
        weekdayExpense[wIdx] += v;
        if (largestExpenseTxn == null || v > Ledger.base(largestExpenseTxn)) {
          largestExpenseTxn = t;
        }
      } else if (Ledger.isRecognizedIncome(t)) {
        weekdayIncome[wIdx] += v;
      }
    }

    final dailyAvgIncome = summary.income / daysSpan;
    // Same cash definition as the summary card's «Expenses paid»
    // (cashOut would also fold refunds into the expense average).
    final dailyAvgExpense = summary.expensePaid / daysSpan;

    const weekdayNames = [
      'Saturday',
      'Sunday',
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
    ];
    final weekdayNet = [
      for (var i = 0; i < 7; i++) weekdayIncome[i] - weekdayExpense[i],
    ];
    final maxWeekdayNet = weekdayNet.fold<double>(
      0,
      (a, b) => a > b.abs() ? a : b.abs(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // One quiet grid; ratio/peak/per-transaction averages and the
        // personal-vs-business repeat were removed as duplicates.
        CardBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _kv(
                      context,
                      'Daily average income',
                      Money.text(dailyAvgIncome, compact: true),
                      SemanticColors.of(context).revenue,
                      fullValue: Money.text(dailyAvgIncome),
                    ),
                  ),
                  Expanded(
                    child: _kv(
                      context,
                      'Daily average expense',
                      Money.text(dailyAvgExpense, compact: true),
                      SemanticColors.of(context).expense,
                      fullValue: Money.text(dailyAvgExpense),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _kv(
                      context,
                      'Largest expense',
                      largestExpenseTxn == null
                          ? '—'
                          : Money.text(
                              Ledger.base(largestExpenseTxn),
                              compact: true,
                            ),
                      SemanticColors.of(context).expense,
                      fullValue: largestExpenseTxn == null
                          ? null
                          : Money.text(Ledger.base(largestExpenseTxn)),
                    ),
                  ),
                  Expanded(
                    child: _kv(
                      context,
                      'Transactions count',
                      Fmt.number(summary.txnCount),
                      onSurface,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (maxWeekdayNet > 0) ...[
          const SizedBox(height: 10),
          CardBox(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Weekday net pattern'.tr,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                for (var i = 0; i < 7; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Semantics(
                      label:
                          '${weekdayNames[i].tr}: ${'Income'.tr} ${Money.text(weekdayIncome[i])}, ${'Expense'.tr} ${Money.text(weekdayExpense[i])}',
                      child: ExcludeSemantics(
                        child: Row(
                          children: [
                            SizedBox(
                              width: 64,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: Text(
                                  weekdayNames[i].tr,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: FontSizes.caption,
                                    color: onSurface.withValues(alpha: 0.75),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(99),
                                child: LinearProgressIndicator(
                                  value: (weekdayNet[i].abs() / maxWeekdayNet)
                                      .clamp(0.0, 1.0),
                                  minHeight: 4,
                                  backgroundColor: SemanticColors.of(context)
                                      .primary
                                      .withValues(alpha: 0.10),
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    SemanticColors.of(context).primary,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Tooltip(
                              message: Money.text(weekdayNet[i]),
                              child: SizedBox(
                              width: 76,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerEnd,
                                child: Text(
                                  Money.text(
                                    weekdayNet[i],
                                    compact: true,
                                    withSymbol: false,
                                  ),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: FontSizes.caption,
                                    fontWeight: FontWeight.w700,
                                    color: weekdayNet[i] >= 0
                                        ? SemanticColors.of(context).revenue
                                        : SemanticColors.of(context).expense,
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
              ],
            ),
          ),
        ],
      ],
    );
  }

  String _rangeLabel(_Range r) => switch (r) {
    _Range.daily => 'Daily',
    _Range.weekly => 'Weekly',
    _Range.thisMonth => 'This month',
    _Range.lastMonth => 'Previous month',
    _Range.threeMonths => 'Last 3 months',
    _Range.sixMonths => 'Last 6 months',
    _Range.thisYear => 'This year',
    _Range.all => 'All',
    _Range.custom => 'Select date range',
  };

  int _monthsBetween(DateTime a, DateTime b) {
    final ja = J.of(a), jb = J.of(b);
    final months = (jb.year - ja.year) * 12 + (jb.month - ja.month) + 1;
    return months.clamp(1, 36);
  }

  Widget _kv(
    BuildContext context,
    String label,
    String value,
    Color color, {
    String? fullValue,
  }) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            label.tr,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: FontSizes.caption,
              color: SemanticColors.of(context).muted,
            ),
          ),
        ),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            value,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: FontSizes.body,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
    if (fullValue == null || fullValue == value) return body;
    return Tooltip(
      message: fullValue,
      child: Semantics(
        label: '${label.tr}: $fullValue',
        child: ExcludeSemantics(child: body),
      ),
    );
  }

  Widget _kvWithDelta(
    BuildContext context, {
    required String label,
    required String value,
    String? fullValue,
    required Color color,
    required double current,
    required double? previous,
    required bool positiveIsGood,
  }) {
    double? deltaRatio;
    if (previous != null && previous > 0) {
      deltaRatio = (current - previous) / previous;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _kv(context, label, value, color, fullValue: fullValue),
        if (deltaRatio != null && deltaRatio.abs() >= 0.01) ...[
          const SizedBox(height: 3),
          Builder(
            builder: (context) {
              final isUp = deltaRatio! >= 0;
              final isGood = isUp == positiveIsGood;
              final badgeColor = isGood
                  ? SemanticColors.of(context).revenue
                  : SemanticColors.of(context).expense;
              final sign = isUp ? '+' : '−';
              // Sign+percent inside one LTR isolate so «+۹۸·۷٪» never
              // renders with the sign stranded on the wrong side.
              final pct = Fmt.percent(deltaRatio.abs());
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  '\u2066$sign$pct\u2069 ${'vs previous period'.tr}',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _exportTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      onTap: onTap,
      leading: Icon(
        icon,
        size: 20,
        color: SemanticColors.of(context).primary,
      ),
      title: Text(
        title.tr,
        style: const TextStyle(
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        subtitle.tr,
        style: const TextStyle(fontSize: FontSizes.caption),
      ),
      trailing: const Icon(Icons.chevron_right_rounded, size: 18),
    );
  }

  Future<void> _run(Future<void> Function() task, String successMessage) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
      if (mounted) showSnack(context, successMessage);
    } catch (e) {
      if (mounted) {
        showSnack(
          context,
          'Could not create file: {error}'.trArgs({'error': '$e'}),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPdf(
    AppRepository repo,
    DateTime from,
    DateTime to,
  ) async {
    await _run(() async {
      // Laid out on the UI isolate (the report reads the live repository),
      // so put a progress dialog on screen before the work starts.
      final bytes = await runWithProgressDialog(
        context,
        'Creating PDF report…',
        () => PdfService.buildReport(
          repo: repo,
          from: from,
          to: to,
          scope: _scope,
        ),
      );
      await Backup.shareBytes(
        fileName: CsvExport.reportFileName(
          from: from,
          to: to,
          scope: _scope?.name ?? 'all',
        ),
        bytes: bytes,
        mimeType: 'application/pdf',
      );
    }, 'PDF report created');
  }

  Future<void> _exportCsv(
    AppRepository repo,
    DateTime from,
    DateTime to,
  ) async {
    await _run(() async {
      final base = repo.settings.base;
      final rows = <List<String>>[
        [
          'Date',
          'Type',
          'Amount',
          'Currency',
          'Rate to base',
          'Equivalent in ${base.code}',
          'Customer',
          'Category',
          'Payment status',
          'Scope',
          'Description',
        ],
        for (final t in (Ledger.filter(
          repo.transactions,
          from: from,
          to: to,
          scope: _scope,
        ).toList()..sort((a, b) => a.date.compareTo(b.date))))
          [
            J.d(t.date, persian: false),
            // Fixed English labels: the headers are English, so the type
            // column must not change with the UI language.
            switch (t.kind) {
              TxnKind.income => 'Income',
              TxnKind.expense => 'Expense',
              TxnKind.receive => 'Receive',
              TxnKind.refund => 'Refund',
              TxnKind.payablePayment => 'Paid out',
              TxnKind.adjustment => 'Balance adjustment',
            },
            // Plain numbers, not grouped text, so the spreadsheet can
            // sum the column.
            CsvExport.plainAmount(
              t.amount,
              decimals: Money.decimals(t.currency),
            ),
            t.currency,
            CsvExport.plainRate(t.rateToBase),
            CsvExport.plainAmount(
              t.amount * t.rateToBase,
              decimals: base.decimals,
            ),
            t.customerId == null ? '' : repo.customerName(t.customerId),
            repo.categoryName(t.categoryId),
            switch (t.kind) {
              TxnKind.income || TxnKind.expense => t.credit ? 'Credit' : 'Cash',
              TxnKind.refund => t.credit ? 'Debt cancellation' : 'Cash refund',
              TxnKind.receive || TxnKind.payablePayment => 'Cash',
              TxnKind.adjustment =>
                t.credit ? 'Debt increased' : 'Debt decreased',
            },
            t.scope.name,
            t.note,
          ],
      ];
      await Backup.shareFile(
        fileName: CsvExport.transactionsFileName(
          from: from,
          to: to,
          scope: _scope?.name ?? 'all',
        ),
        content: CsvExport.fromRows(rows),
        mimeType: 'text/csv',
      );
    }, 'CSV file created');
  }

  Future<void> _exportCustomersCsv(AppRepository repo) async {
    await _run(() async {
      final balances = repo.balancesMap();
      final base = repo.settings.base;
      final rows = <List<String>>[
        [
          'Name',
          'Phone',
          'Telegram',
          'Balance (${base.code})',
          'Status',
          'Archived',
          'Note',
        ],
        for (final c in repo.customers)
          [
            c.name,
            c.phone,
            c.telegram,
            CsvExport.plainAmount(balances[c.id] ?? 0, decimals: base.decimals),
            (balances[c.id] ?? 0) > 0.5
                ? 'Debtor'
                : (balances[c.id] ?? 0) < -0.5
                ? 'Creditor'
                : 'Settled',
            c.archived ? 'yes' : 'no',
            c.note,
          ],
      ];
      await Backup.shareFile(
        fileName: CsvExport.customersFileName(on: DateTime.now()),
        content: CsvExport.fromRows(rows),
        mimeType: 'text/csv',
      );
    }, 'CSV file created');
  }
}

class _MiniCategoryDonutCard extends StatelessWidget {
  const _MiniCategoryDonutCard({
    required this.title,
    required this.total,
    required this.accentColor,
    required this.data,
    required this.palette,
  });

  final String title;
  final double total;
  final Color accentColor;
  final Map<String, double> data;
  final List<Color> palette;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final sorted = data.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final sum = sorted.fold<double>(0, (s, e) => s + e.value);
    // Dashboard rule: top 3 + سایر, never a rainbow of thin slices.
    final entries = <MapEntry<String, double>>[
      ...sorted.take(3),
      if (sorted.length > 3)
        MapEntry(
          'Other',
          sorted.skip(3).fold<double>(0, (s, e) => s + e.value),
        ),
    ];

    return CardBox(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: onSurface.withValues(alpha: 0.78),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Semantics(
            image: true,
            label: entries.isEmpty
                ? '$title. ${'No data in this period'.tr}'
                : 'Category chart. Total {total}. Largest category {category} with {share}.'
                      .trArgs({
                        'total': Money.text(sum),
                        'category': entries.first.key.tr,
                        'share': Fmt.percent(entries.first.value / sum),
                      }),
            child: ExcludeSemantics(
              child: SizedBox(
                height: 112,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    PieChart(
                      PieChartData(
                        sectionsSpace: entries.length > 1 ? 2 : 0,
                        centerSpaceRadius: 34,
                        startDegreeOffset: -90,
                        sections: entries.isEmpty
                            ? [
                                PieChartSectionData(
                                  value: 1,
                                  color: onSurface.withValues(alpha: 0.08),
                                  radius: 15,
                                  showTitle: false,
                                ),
                              ]
                            : [
                                for (var i = 0; i < entries.length; i++)
                                  PieChartSectionData(
                                    value: entries[i].value,
                                    color: palette[i % palette.length],
                                    radius: 16,
                                    cornerRadius: 4,
                                    showTitle: false,
                                  ),
                              ],
                      ),
                    ),
                    Tooltip(
                      message: Money.text(total),
                      child: SizedBox(
                      width: 58,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: MoneyText(
                          total,
                          compact: true,
                          withSymbol: false,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            fontWeight: FontWeight.w700,
                            color: entries.isEmpty
                                ? SemanticColors.of(context).muted
                                : accentColor,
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
          const SizedBox(height: 8),
          if (entries.isEmpty)
            Center(
              child: Text(
                '—',
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: SemanticColors.of(context).muted,
                ),
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < entries.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: palette[i % palette.length],
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              entries[i].key.tr,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                color: onSurface.withValues(alpha: 0.78),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: palette[i % palette.length].withValues(
                              alpha: 0.14,
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            sum > 0 ? Fmt.percent(entries[i].value / sum) : '',
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                              fontSize: FontSizes.caption,
                              fontWeight: FontWeight.w700,
                              color: onSurface.withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _CategoryAccumulator {
  final amounts = <String, double>{};
  final counts = <String, int>{};
  final names = <String, String>{};
  final subcats = <String, Map<String, double>>{};
  final txnsByCat = <String, List<Txn>>{};
}

/// Whole-word «بلوبانک» / «بلو بانک» / "blu bank" / "blubank" only: a bare
/// «بلو» / "blu" also matched «تابلو», «بلوک», «بلوز» and "blue", sending
/// unrelated notes to Blu Bank in the sources report.
final RegExp _bluBankRe = RegExp(
  r'(^|[^\p{L}\p{N}])(بلو\s?بانک|blu\s?bank)(?![\p{L}\p{N}])',
  unicode: true,
);

@visibleForTesting
bool noteMentionsBluBank(String note) =>
    _bluBankRe.hasMatch(note.toLowerCase().replaceAll('\u200c', ''));
