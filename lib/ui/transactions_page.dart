import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/debounce.dart';
import '../core/jalali_utils.dart';
import '../core/money.dart';
import '../core/persian_text.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'design.dart';
import 'forms/transaction_edit_page.dart';
import 'widgets/txn_actions.dart';
import 'widgets/widgets.dart';

import '../core/localization.dart';

/// The four plain buckets the user approved: everything, sales,
/// money received from customers, and money out. Adjustment/refund
/// rows live under «همه» (and search) instead of adding more chips.
enum _TxnFilter { all, sale, receive, expense }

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
  _TxnFilter _filter = _TxnFilter.all;
  String _q = '';
  bool _filtersOpen = false;
  bool _searchAllMonths = true;

  // Derived-list cache. Every build used to re-filter, re-sort and
  // re-group the whole ledger (plus a full paid-by-subscription scan
  // and a linear SMS-history lookup per searched row), even for
  // rebuilds that changed nothing here — a parent rebuild, a theme
  // flip, returning to the tab. Repository lists are only ever
  // replaced, never mutated in place, so identity + the page's own
  // filter state is a sound cache key.
  List<Txn>? _cacheTxns;
  List<Customer>? _cacheCustomers;
  List<Category>? _cacheCategories;
  List<dynamic>? _cacheSmsHistory;
  String? _cacheKey;
  List<MapEntry<String, List<Txn>>>? _cachedGroups;
  Map<String, double>? _cachedPaidBySubscription;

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
      _filter = _TxnFilter.all;
    });
  }

  int get _activeFilterCount =>
      (context.read<AppRepository>().scopeFilter == null ? 0 : 1) +
      (_filter == _TxnFilter.all ? 0 : 1);

  bool _matchesFilter(Txn t) => switch (_filter) {
    _TxnFilter.all => true,
    _TxnFilter.sale => t.kind == TxnKind.income,
    _TxnFilter.receive => t.kind == TxnKind.receive,
    _TxnFilter.expense =>
      t.kind == TxnKind.expense ||
          t.kind == TxnKind.refund ||
          t.kind == TxnKind.payablePayment,
  };

  Widget _buildFilterChips(BuildContext context) {
    final items = <(_TxnFilter, String)>[
      (_TxnFilter.all, 'All'.tr),
      (_TxnFilter.sale, 'Sale'.tr),
      (_TxnFilter.receive, 'Receive'.tr),
      (_TxnFilter.expense, 'Expense'.tr),
    ];
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: Insets.sm),
          Expanded(
            child: Semantics(
              button: true,
              selected: _filter == items[i].$1,
              label: items[i].$2,
              child: GestureDetector(
                key: ValueKey('txn_filter_${items[i].$1.name}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _filter = items[i].$1),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: _filter == items[i].$1
                        ? SemanticColors.of(context).primary
                        : Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(
                      color: _filter == items[i].$1
                          ? SemanticColors.of(context).primary
                          : Theme.of(context).dividerColor,
                    ),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      items[i].$2,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        fontWeight: FontWeight.w700,
                        color: _filter == items[i].$1
                            ? Theme.of(context).colorScheme.onPrimary
                            : SemanticColors.of(context).muted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _summaryBox(
    BuildContext context, {
    required String label,
    required double value,
    required Color color,
    required Key key,
  }) {
    return Expanded(
      child: Semantics(
        label: '$label ${Money.text(value)}',
        child: ExcludeSemantics(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            child: Column(
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    color: SemanticColors.of(context).muted,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    key: key,
                    Money.text(value, compact: true),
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
            ),
          ),
        ),
      ),
    );
  }

  String _dayLabel(DateTime date) {
    final day = J.dateOnly(date);
    final today = J.today;
    if (day == today) return '${'Today'.tr} · ${J.dShort(date)}';
    if (day == J.addDays(today, -1)) {
      return '${'Yesterday'.tr} · ${J.dShort(date)}';
    }
    return J.dFull(date);
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final monthStart = J.startOfMonth(
      J.addMonths(DateTime.now(), _monthOffset),
    );
    final monthEnd = J.endOfMonth(monthStart);
    final summary = repo.summary(
      from: monthStart,
      to: monthEnd,
      scope: repo.scopeFilter,
    );

    final cacheKey =
        '${repo.scopeFilter}|$_filter|$_q|$_monthOffset|'
        '$_searchAllMonths|${repo.settings.languageCode}|'
        '${monthStart.year}-${monthStart.month}';
    final cacheHit =
        identical(_cacheTxns, repo.transactions) &&
        identical(_cacheCustomers, repo.customers) &&
        identical(_cacheCategories, repo.categories) &&
        identical(_cacheSmsHistory, repo.smsHistory) &&
        _cacheKey == cacheKey &&
        _cachedGroups != null;
    if (!cacheHit) {
      _cacheTxns = repo.transactions;
      _cacheCustomers = repo.customers;
      _cacheCategories = repo.categories;
      _cacheSmsHistory = repo.smsHistory;
      _cacheKey = cacheKey;

      final startBound = J.startOfDay(monthStart);
      final endBound = J.endOfDay(monthEnd);
      // Persian-folded on both sides: Arabic ي/ك, ZWNJ and digit variants
      // used to miss.
      final folded = PersianText.fold(_q);
      final q = folded.isEmpty ? null : folded;
      // Bank name per transaction, indexed once instead of a linear
      // history scan for every searched row.
      final bankByTxnId = q == null
          ? const <String, String>{}
          : {
              for (final e in repo.smsHistory)
                if (e.transactionId != null && (e.bankName ?? '').isNotEmpty)
                  e.transactionId!: e.bankName!,
            };

      final list = repo.scopeTxns(repo.scopeFilter).where((t) {
        final enforceMonthBounds = q == null || !_searchAllMonths;
        if (enforceMonthBounds &&
            (t.date.isBefore(startBound) || t.date.isAfter(endBound))) {
          return false;
        }
        if (!_matchesFilter(t)) return false;
        if (q != null) {
          final matchNote =
              PersianText.fold(t.note).contains(q) ||
              PersianText.fold(t.note.tr).contains(q);
          final matchCustomer = PersianText.fold(
            repo.customerName(t.customerId),
          ).contains(q);
          final matchCategory = PersianText.fold(
            repo.categoryName(t.categoryId),
          ).contains(q);
          final matchKind =
              PersianText.fold(t.kind.label).contains(q) ||
              PersianText.fold(t.kind.shortLabel).contains(q);
          final matchAmount = t.amount.toStringAsFixed(0).contains(q);
          final smsBank = bankByTxnId[t.id] ?? '';
          final matchBank =
              smsBank.isNotEmpty &&
              (PersianText.fold(smsBank).contains(q) ||
                  PersianText.fold(smsBank.tr).contains(q));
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
      }).toList()
        // Newest first, always — the order the user reads the month in.
        ..sort((a, b) {
          final byDate = b.date.compareTo(a.date);
          return byDate != 0 ? byDate : b.createdAt.compareTo(a.createdAt);
        });

      // Group by day, newest day first (list is already sorted).
      final groups = <String, List<Txn>>{};
      for (final t in list) {
        groups.putIfAbsent(J.d(t.date), () => []).add(t);
      }
      _cachedGroups = groups.entries.toList(growable: false);

      // Paid-so-far per subscription, so a sale row can say honestly
      // «۳۵٬۰۰۰ پرداخت • ۱۵۵٬۰۰۰ بدهی» instead of looking like cash in.
      final paidBySubscription = <String, double>{};
      for (final t in repo.transactions) {
        if (t.kind == TxnKind.receive && t.subscriptionId != null) {
          paidBySubscription[t.subscriptionId!] =
              (paidBySubscription[t.subscriptionId!] ?? 0) +
              t.amount * t.rateToBase;
        }
      }
      _cachedPaidBySubscription = paidBySubscription;
    }
    final groupList = _cachedGroups!;
    final paidBySubscription = _cachedPaidBySubscription!;
    final hasActiveFilters = _q.isNotEmpty || _activeFilterCount > 0;

    return Column(
      children: [
        // Month header: «تراکنش‌ها · آذر» with month navigation.
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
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
                child: Text(
                  '${'Transactions'.tr} · ${J.mLabel(monthStart)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w700,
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
        // Searching all months: the list spans every month, but these
        // boxes only ever summed the current one, so the two disagreed.
        // Say what the list shows instead of showing month totals.
        if (_q.trim().isNotEmpty && _searchAllMonths)
          Padding(
            key: const ValueKey('txn_all_months_note'),
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Text(
              'Showing results across all months'.tr,
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: SemanticColors.of(context).muted,
              ),
            ),
          )
        else
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Row(
            children: [
              _summaryBox(
                context,
                label: 'Income'.tr,
                value: summary.cashIn,
                color: SemanticColors.of(context).revenue,
                key: const ValueKey('txn_month_income'),
              ),
              const SizedBox(width: Insets.sm),
              _summaryBox(
                context,
                label: 'Expense'.tr,
                value: summary.cashOut,
                color: SemanticColors.of(context).expense,
                key: const ValueKey('txn_month_expense'),
              ),
              const SizedBox(width: Insets.sm),
              _summaryBox(
                context,
                label: 'Balance'.tr,
                value: summary.netCash,
                color: summary.netCash < 0
                    ? SemanticColors.of(context).expense
                    : Theme.of(context).colorScheme.onSurface,
                key: const ValueKey('txn_month_balance'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Column(
            children: [
              _buildFilterChips(context),
              const SizedBox(height: 8),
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
                    activeCount: repo.scopeFilter == null ? 0 : 1,
                    expanded: _filtersOpen,
                    onPressed: () =>
                        setState(() => _filtersOpen = !_filtersOpen),
                  ),
                ],
              ),
              if (_q.isNotEmpty) ...[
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
              if (repo.scopeFilter != null && !_filtersOpen) ...[
                const SizedBox(height: Insets.sm),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilterPill(
                    label: repo.scopeFilter!.label,
                    icon: Icons.pie_chart_outline_rounded,
                    onClear: () => repo.setScopeFilter(null),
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
                            FilterPanelLabel('Scope'),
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
          child: groupList.isEmpty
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
                      padding: const EdgeInsets.fromLTRB(
                        16,
                        4,
                        16,
                        Insets.listBottom,
                      ),
                      // ignore: deprecated_member_use
                      cacheExtent: 600,
                      itemCount: groupList.length,
                      itemBuilder: (context, groupIndex) {
                        final entry = groupList[groupIndex];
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
                                  child: Text(
                                    _dayLabel(entry.value.first.date),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: FontSizes.caption,
                                      fontWeight: FontWeight.w700,
                                      color: SemanticColors.of(context).muted,
                                    ),
                                  ),
                                ),
                                Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: Column(
                                    children: [
                                      for (
                                        var i = 0;
                                        i < entry.value.length;
                                        i++
                                      ) ...[
                                        SwipeActions(
                                          key: ValueKey(
                                            'txn-swipe-${entry.value[i].id}',
                                          ),
                                          actions: txnSwipeActions(
                                            context,
                                            entry.value[i],
                                            repo,
                                          ),
                                          child: _TxnRow(
                                            txn: entry.value[i],
                                            repo: repo,
                                            paidForSubscription:
                                                entry.value[i].subscriptionId ==
                                                    null
                                                ? 0
                                                : paidBySubscription[entry
                                                          .value[i]
                                                          .subscriptionId] ??
                                                      0,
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
                                            color: Theme.of(
                                              context,
                                            ).dividerColor,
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

/// One transaction, readable at a glance: who/what, a small type tag,
/// one clarifying subtitle, and a signed coloured amount. A credit
/// sale is neutral and unsigned — it is not cash in the box — and its
/// subtitle splits paid vs still-owed.
class _TxnRow extends StatelessWidget {
  const _TxnRow({
    required this.txn,
    required this.repo,
    required this.paidForSubscription,
    required this.onTap,
  });

  final Txn txn;
  final AppRepository repo;
  final double paidForSubscription;
  final VoidCallback onTap;

  String get _planText {
    final sub = repo.subscriptionById(txn.subscriptionId);
    if (sub != null && sub.planName.trim().isNotEmpty) {
      return sub.planName.trim().tr;
    }
    var note = txn.note.trim();
    for (final prefix in [
      'Sale: ',
      'Renewal: ',
      'Payment for ',
      'فروش: ',
      'تمدید: ',
      'پرداخت برای ',
    ]) {
      if (note.startsWith(prefix)) {
        note = note.substring(prefix.length);
        break;
      }
    }
    return note.tr;
  }

  bool get _isRenewal =>
      txn.note.trim().startsWith('Renewal:') ||
      txn.note.trim().startsWith('تمدید:');

  @override
  Widget build(BuildContext context) {
    final semantic = SemanticColors.of(context);
    final customer = repo.customerById(txn.customerId);
    final category = repo.categoryName(txn.categoryId).tr;
    final baseAmount = txn.amount * txn.rateToBase;
    final owed = baseAmount - paidForSubscription;
    final isUnpaidSale =
        txn.kind == TxnKind.income &&
        txn.subscriptionId != null &&
        owed > 0.5;

    final title =
        (txn.scope != TxnScope.personal && customer != null)
        ? customer.name
        : category.isNotEmpty
        ? category
        : _planText.isNotEmpty
        ? _planText
        : txn.kind.label;

    final (tag, tagColor) = switch (txn.kind) {
      TxnKind.income when isUnpaidSale => ('Credit sale', semantic.warning),
      TxnKind.income when txn.subscriptionId != null && _isRenewal => (
        'Renewal',
        semantic.revenue,
      ),
      TxnKind.income when txn.subscriptionId != null => (
        'Sale',
        semantic.revenue,
      ),
      TxnKind.income => ('Income', semantic.revenue),
      TxnKind.receive => ('Receive debt', semantic.receivable),
      TxnKind.expense => ('Expense', semantic.expense),
      TxnKind.refund => ('Refund', semantic.expense),
      TxnKind.payablePayment => ('Paid out', semantic.expense),
      TxnKind.adjustment => ('Balance adjustment', semantic.muted),
    };

    final subtitleParts = <String>[];
    switch (txn.kind) {
      case TxnKind.income:
        if (_planText.isNotEmpty && _planText != title) {
          subtitleParts.add(_planText);
        }
        if (isUnpaidSale) {
          subtitleParts.add(
            '${Money.text(paidForSubscription, withSymbol: false)} '
            '${'paid'.tr} • ${Money.text(owed, withSymbol: false)} '
            '${'debt'.tr}',
          );
        } else if (txn.subscriptionId != null) {
          subtitleParts.add('Paid in full'.tr);
        } else if (category.isNotEmpty && category != title) {
          subtitleParts.add(category);
        }
      case TxnKind.receive:
        if (_planText.isNotEmpty && _planText != title) {
          subtitleParts.add(_planText);
        }
        if (customer != null) {
          final balance = repo.balanceOf(customer);
          subtitleParts.add(
            balance > 0.5
                ? '${'Remaining debt'.tr}: ${Money.text(balance)}'
                : balance < -0.5
                ? '${'Current balance'.tr}: ${Money.text(balance.abs())}'
                : '${'Balance'.tr}: ${Money.text(0, withSymbol: false)}',
          );
        }
      case TxnKind.expense:
        subtitleParts.add(txn.scope.label);
        if (txn.credit) subtitleParts.add('Credit'.tr);
      case TxnKind.refund:
        subtitleParts.add(
          (txn.credit ? 'Debt cancellation' : 'Cash refund').tr,
        );
      case TxnKind.payablePayment:
        subtitleParts.add(txn.scope.label);
      case TxnKind.adjustment:
        subtitleParts.add(
          (txn.credit ? 'Debt increased' : 'Debt decreased').tr,
        );
    }
    // The user's own note must stay visible on the row (it was lost
    // for expenses in the redesign); skip it only when the title or
    // subtitle already carries the same text.
    final noteText = _planText;
    if (noteText.isNotEmpty &&
        noteText != title &&
        !subtitleParts.contains(noteText)) {
      subtitleParts.insert(0, noteText);
    }
    final subtitle = subtitleParts.join(' • ');

    // Signed, coloured cash; no-cash rows (credit sale, adjustment)
    // stay neutral and unsigned so they never read as money moved.
    final direction = txn.cashDirection;
    final amountColor = direction > 0
        ? semantic.revenue
        : direction < 0
        ? semantic.expense
        : semantic.muted;
    final amountText = Money.text(
      direction == 0 ? txn.amount : txn.amount * direction,
      currency: txn.currency,
      signed: direction != 0,
    );

    return Semantics(
      button: true,
      label: '$title, ${tag.tr}, $subtitle, $amountText',
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Flexible(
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
                        const SizedBox(width: Insets.sm),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: TagChip(tag, color: tagColor, dense: true),
                          ),
                        ),
                      ],
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: semantic.muted,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: Insets.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 140),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    amountText,
                    maxLines: 1,
                    softWrap: false,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: FontSizes.body,
                      fontWeight: FontWeight.w700,
                      color: amountColor,
                    ),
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
