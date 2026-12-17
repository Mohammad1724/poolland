import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/debounce.dart';
import '../core/format_utils.dart';
import '../core/haptics.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'customer_detail_page.dart';
import 'design.dart';
import 'forms/payment_sheet.dart';
import 'forms/sell_subscription_page.dart';
import 'motion_kit.dart';
import 'widgets/widgets.dart';

class SubscriptionsPage extends StatefulWidget {
  const SubscriptionsPage({super.key, this.controller});

  /// Owned by the shell, so tapping the already-open tab can scroll this page
  /// back to the top. Tests and other callers can leave it null.
  final ScrollController? controller;

  @override
  State<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

enum _SubFilter { all, active, soon, expired }

enum _SubSort { nearestExpiry, newestSale, highestAmount }

class _SubscriptionsPageState extends State<SubscriptionsPage> {
  final _searchDebouncer = Debouncer();
  final _searchController = TextEditingController();
  _SubFilter _filter = _SubFilter.all;
  _SubSort _sort = _SubSort.nearestExpiry;
  bool _showHistory = false;
  String _q = '';
  bool _filtersOpen = false;

  @override
  void dispose() {
    _searchDebouncer.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    final query = value.trim();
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
    setState(() {
      _q = '';
      _filter = _SubFilter.all;
      _sort = _SubSort.nearestExpiry;
      _showHistory = false;
    });
  }

  void _copyReminder(
    BuildContext context,
    Subscription s,
    Customer? c,
    double balance,
    int reminderDays,
  ) {
    final days = Ledger.daysLeft(s);
    final status = Ledger.subStatus(s, reminderDays: reminderDays);
    final statusText = status == SubStatus.expired
        ? '${'Expired'.tr} ${Fmt.expiryLabel(days)}'
        : Fmt.expiryLabel(days);
    final lines = <String>[
      'Hello {name}\nSubscription: {plan}\nExpiry date: {date} ({status})\nRenewal amount: {amount}'
          .trArgs({
            'name': c?.name ?? 'Customer'.tr,
            'plan': s.planName.tr,
            'date': J.d(s.endDate),
            'status': statusText,
            'amount': Money.text(s.amount, currency: s.currency),
          }),
      if (balance > 0.5)
        'Previous balance due: {debt}'.trArgs({'debt': Money.text(balance)}),
    ];
    Clipboard.setData(ClipboardData(text: lines.join('\n')));
    showSnack(context, 'Reminder message copied');
  }

  Future<void> _subscriptionActions(
    BuildContext context,
    Subscription s,
    Customer? c,
    double balance,
    int reminderDays,
  ) async {
    Haptics.tap();
    final repo = context.read<AppRepository>();
    final choice = await showLedgerSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetHandle(),
              const SizedBox(height: 8),
              ListTile(
                dense: true,
                minTileHeight: Taps.minHeight,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Icon(
                  Icons.copy_rounded,
                  color: SemanticColors.of(context).receivable,
                ),
                title: Text('Copy renewal reminder'.tr),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
              ListTile(
                dense: true,
                minTileHeight: Taps.minHeight,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Icon(
                  Icons.autorenew_rounded,
                  color: SemanticColors.of(context).info,
                ),
                title: Text('Renew'.tr),
                onTap: () => Navigator.pop(ctx, 'renew'),
              ),
              ListTile(
                dense: true,
                minTileHeight: Taps.minHeight,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Icon(
                  Icons.edit_outlined,
                  color: SemanticColors.of(context).payable,
                ),
                title: Text('Edit subscription'.tr),
                onTap: () => Navigator.pop(ctx, 'edit'),
              ),
              if (c != null)
                ListTile(
                  dense: true,
                  minTileHeight: Taps.minHeight,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: Icon(
                    Icons.call_received_rounded,
                    color: SemanticColors.of(context).revenue,
                  ),
                  title: Text('Receive from customer'.tr),
                  onTap: () => Navigator.pop(ctx, 'receive'),
                ),
              const Divider(height: 1),
              ListTile(
                dense: true,
                minTileHeight: Taps.minHeight,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: SemanticColors.of(context).expense,
                ),
                title: Text(
                  'Delete subscription'.tr,
                  style: TextStyle(color: SemanticColors.of(context).expense),
                ),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'copy') {
      _copyReminder(context, s, c, balance, reminderDays);
    } else if (choice == 'renew') {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SellSubscriptionPage(renewFrom: s)),
      );
    } else if (choice == 'edit') {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SellSubscriptionPage(existing: s)),
      );
    } else if (choice == 'receive' && c != null) {
      await showPaymentSheet(context, customer: c, isReceive: true);
    } else if (choice == 'delete') {
      final ok = await confirmDialog(
        context,
        title: 'Delete subscription'.tr,
        message: 'Delete this subscription? Recorded transactions will stay in the ledger.'
            .tr,
        okLabel: 'Delete'.tr,
        danger: true,
      );
      if (ok && context.mounted) {
        await repo.deleteSubscription(s.id);
        if (context.mounted) showSnack(context, 'Subscription deleted');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final reminder = repo.settings.reminderDays;
    final compact = MediaQuery.sizeOf(context).width < 360;
    final balances = repo.balancesMap();

    final allSubs = repo.subscriptions;
    final superseded = Ledger.supersededIds(allSubs);
    final hasSuperseded = superseded.isNotEmpty;
    final visiblePool = _showHistory
        ? [...allSubs]
        : allSubs.where((s) => !superseded.contains(s.id)).toList();

    final query = Fmt.normalizeDigits(_q.trim().toLowerCase());
    final matchingSubs = query.isEmpty
        ? visiblePool
        : visiblePool
              .where(
                (s) =>
                    Fmt.normalizeDigits(
                      repo.customerName(s.customerId).toLowerCase(),
                    ).contains(query) ||
                    Fmt.normalizeDigits(s.planName.toLowerCase())
                        .contains(query) ||
                    Fmt.normalizeDigits(s.planName.tr.toLowerCase())
                        .contains(query),
              )
              .toList();

    final statusById = <String, SubStatus>{
      for (final s in matchingSubs)
        s.id: Ledger.subStatus(s, reminderDays: reminder),
    };

    var activeCount = 0;
    var soonCount = 0;
    var expiredCount = 0;
    for (final s in matchingSubs) {
      switch (statusById[s.id]!) {
        case SubStatus.active:
          activeCount++;
        case SubStatus.expiringSoon:
          soonCount++;
        case SubStatus.expired:
          expiredCount++;
      }
    }

    double baseAmount(Subscription s) =>
        s.amount * repo.settings.currency(s.currency).rateToBase;

    final list = matchingSubs.where((s) {
      final st = statusById[s.id]!;
      return switch (_filter) {
        _SubFilter.all => true,
        _SubFilter.active => st == SubStatus.active,
        _SubFilter.soon => st == SubStatus.expiringSoon,
        _SubFilter.expired => st == SubStatus.expired,
      };
    }).toList();

    switch (_sort) {
      case _SubSort.nearestExpiry:
        list.sort((a, b) => a.endDate.compareTo(b.endDate));
      case _SubSort.newestSale:
        list.sort((a, b) => b.startDate.compareTo(a.startDate));
      case _SubSort.highestAmount:
        list.sort((a, b) => baseAmount(b).compareTo(baseAmount(a)));
    }

    final isFirstRun =
        _q.isEmpty && _filter == _SubFilter.all && allSubs.isEmpty;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: SearchField(
                      controller: _searchController,
                      hint: 'Search customers or plans...',
                      onChanged: _onSearchChanged,
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  FilterToggleButton(
                    activeCount:
                        (_sort == _SubSort.nearestExpiry ? 0 : 1) +
                        (_showHistory ? 1 : 0),
                    expanded: _filtersOpen,
                    onPressed: () =>
                        setState(() => _filtersOpen = !_filtersOpen),
                  ),
                ],
              ),
              if (allSubs.isNotEmpty) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _SubSummaryPill(
                        label: 'Active'.tr,
                        count: activeCount,
                        color: SemanticColors.of(context).revenue,
                        selected: _filter == _SubFilter.active,
                        onTap: () => setState(() {
                          _filter = _filter == _SubFilter.active
                              ? _SubFilter.all
                              : _SubFilter.active;
                        }),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _SubSummaryPill(
                        label: 'Expiring soon'.tr,
                        count: soonCount,
                        color: SemanticColors.of(context).warning,
                        selected: _filter == _SubFilter.soon,
                        onTap: () => setState(() {
                          _filter = _filter == _SubFilter.soon
                              ? _SubFilter.all
                              : _SubFilter.soon;
                        }),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _SubSummaryPill(
                        label: 'Expired'.tr,
                        count: expiredCount,
                        color: SemanticColors.of(context).expense,
                        selected: _filter == _SubFilter.expired,
                        onTap: () => setState(() {
                          _filter = _filter == _SubFilter.expired
                              ? _SubFilter.all
                              : _SubFilter.expired;
                        }),
                      ),
                    ),
                  ],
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
                            // Status filtering lives on the summary
                            // pills above (tap toggles); the panel only
                            // holds sort + history, so the same choice
                            // never appears twice on one screen.
                            Text(
                              'Sort by'.tr,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w600,
                                color: onSurface.withValues(alpha: 0.6),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: Insets.sm,
                              runSpacing: Insets.sm,
                              children: [
                                _sortPill(
                                  'Nearest expiry',
                                  _SubSort.nearestExpiry,
                                ),
                                _sortPill('Newest sale', _SubSort.newestSale),
                                _sortPill(
                                  'Highest amount',
                                  _SubSort.highestAmount,
                                ),
                              ],
                            ),
                            if (hasSuperseded) ...[
                              const SizedBox(height: Insets.sm),
                              _historyPill('Show renewed history'),
                            ],
                          ],
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? EmptyState(
                  onRefresh: () => repo.refreshAll(),
                  icon: Icons.vpn_key_outlined,
                  title: isFirstRun
                      ? 'No subscriptions found'
                      : 'No items found',
                  text: isFirstRun
                      ? 'Record a sale to automatically create a customer subscription and expiry date.'
                      : 'Try a different search or filter.',
                  actionLabel: isFirstRun
                      ? 'Sell a subscription'
                      : 'Clear search and filters',
                  onAction: isFirstRun
                      ? () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const SellSubscriptionPage(),
                          ),
                        )
                      : _clearSearchAndFilters,
                )
              : RepaintBoundary(
                  child: RefreshIndicator(
                    onRefresh: () => repo.refreshAll(),
                    color: Theme.of(context).colorScheme.primary,
                    child: ListView.separated(
                      controller: widget.controller,
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 152),
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 9),
                      itemBuilder: (context, i) {
                        final s = list[i];
                        final c = repo.customerById(s.customerId);
                        final balance = c == null
                            ? 0.0
                            : (balances[c.id] ?? 0.0);
                        final status =
                            statusById[s.id] ??
                            Ledger.subStatus(s, reminderDays: reminder);
                        final days = Ledger.daysLeft(s);
                        final progress = _progress(s);
                        return EnterMotion(
                          index: i,
                          child: RepaintBoundary(
                            child: CardBox(
                              onTap: c == null
                                  ? null
                                  : () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            CustomerDetailPage(customer: c),
                                      ),
                                    ),
                              onLongPress: () => _subscriptionActions(
                                context,
                                s,
                                c,
                                balance,
                                reminder,
                              ),
                              child: Column(
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    c?.name ?? 'No customer'.tr,
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: const TextStyle(
                                                      fontSize: FontSizes.body,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                                if (balance > 0.5) ...[
                                                  const SizedBox(width: 6),
                                                  TagChip(
                                                    'Debtor'.tr,
                                                    color: SemanticColors.of(
                                                      context,
                                                    ).expense,
                                                    dense: true,
                                                  ),
                                                ],
                                              ],
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              s.planName.tr,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: FontSizes.caption,
                                                color: onSurface.withValues(
                                                  alpha: 0.65,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ConstrainedBox(
                                        constraints: compact
                                            ? const BoxConstraints(
                                                maxWidth: 132,
                                              )
                                            : const BoxConstraints(),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            CopyMoney(
                                              value: s.amount,
                                              child: MoneyText(
                                                s.amount,
                                                currency: s.currency,
                                                compact: compact,
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: FontSizes.body,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            TagChip(
                                              Fmt.relativeExpiry(days),
                                              color: status.colorIn(
                                                SemanticColors.of(context),
                                              ),
                                              dense: true,
                                              maxWidth: compact ? 132 : null,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (status != SubStatus.expired) ...[
                                    const SizedBox(height: 10),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        value: progress,
                                        minHeight: 5,
                                        backgroundColor: Theme.of(context)
                                            .colorScheme
                                            .primary
                                            .withValues(alpha: 0.1),
                                        valueColor: AlwaysStoppedAnimation(
                                          status.colorIn(
                                            SemanticColors.of(context),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.date_range_rounded,
                                        size: 14,
                                        color: onSurface.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          child: Text(
                                            '{from} to {to}'.trArgs({
                                              'from': J.d(s.startDate),
                                              'to': J.d(s.endDate),
                                            }),
                                            maxLines: 1,
                                            softWrap: false,
                                            style: TextStyle(
                                              fontSize: FontSizes.caption,
                                              color: onSurface.withValues(
                                                alpha: 0.6,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      TextButton.icon(
                                        onPressed: () => Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) =>
                                                SellSubscriptionPage(
                                                  renewFrom: s,
                                                ),
                                          ),
                                        ),
                                        icon: const Icon(
                                          Icons.autorenew_rounded,
                                          size: 16,
                                        ),
                                        label: Text(
                                          'Renew'.tr,
                                          style: const TextStyle(
                                            fontSize: FontSizes.caption,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(
                                          minWidth: 28,
                                          minHeight: 28,
                                        ),
                                        icon: Icon(
                                          Icons.more_vert_rounded,
                                          size: 18,
                                          color: onSurface.withValues(
                                            alpha: 0.55,
                                          ),
                                        ),
                                        onPressed: () => _subscriptionActions(
                                          context,
                                          s,
                                          c,
                                          balance,
                                          reminder,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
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

  double _progress(Subscription s) {
    final start = J.startOfDay(s.startDate);
    final end = J.startOfDay(s.endDate);
    final total = J.daysBetween(start, end);
    if (total <= 0) {
      return Ledger.daysLeft(s) < 0 ? 1.0 : 0.5;
    }
    final passed = J.daysBetween(start, J.today);
    return (passed / total).clamp(0.0, 1.0);
  }

  // One chip system everywhere (same AppChoiceChip as customers).
  Widget _sortPill(String label, _SubSort value) => AppChoiceChip(
    selected: _sort == value,
    showCheckmark: false,
    onSelected: (_) => setState(() => _sort = value),
    label: Text(label.tr),
  );

  Widget _historyPill(String label) => AppChoiceChip(
    selected: _showHistory,
    showCheckmark: false,
    onSelected: (_) => setState(() => _showHistory = !_showHistory),
    label: Text(label.tr),
  );
}

class _SubSummaryPill extends StatelessWidget {
  const _SubSummaryPill({
    required this.label,
    required this.count,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    // The summary pill IS the status filter: tapping toggles it.
    return Semantics(
      button: true,
      selected: selected,
      label: '$label (${Fmt.number(count)})',
      hint: 'Tap to filter'.tr,
      child: InkWell(
        key: ValueKey('sub_summary_$label'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.14)
                : color.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? color.withValues(alpha: 0.45)
                  : color.withValues(alpha: 0.18),
              width: selected ? 1.2 : 1.0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w600,
                    color: onSurface.withValues(alpha: 0.78),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                Fmt.number(count),
                maxLines: 1,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
