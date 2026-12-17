import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import 'package:flutter/material.dart';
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
import 'motion_kit.dart';
import 'forms/contact_edit_page.dart';
import 'forms/payment_sheet.dart';
import 'widgets/reminder_actions.dart';
import 'widgets/widgets.dart';

class CustomersPage extends StatefulWidget {
  const CustomersPage({super.key, this.controller});

  /// Owned by the shell, so tapping the already-open tab can scroll this page
  /// back to the top. Tests and other callers can leave it null.
  final ScrollController? controller;

  @override
  State<CustomersPage> createState() => _CustomersPageState();
}

enum _Filter { all, debtors, creditors }

enum _CustomerSort { urgency, name, highestDebt, nearestExpiry }

class _CustomersPageState extends State<CustomersPage> {
  static final RegExp _nonDigitRe = RegExp(r'[^0-9]');
  static final RegExp _phoneQueryRe = RegExp(r'^[0-9\s()+./-]+$');

  final _searchDebouncer = Debouncer();
  final _searchController = TextEditingController();
  String _q = '';
  _Filter _filter = _Filter.all;
  _CustomerSort _sort = _CustomerSort.urgency;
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

  /// Long-press shortcut sheet for a customer row.
  Future<void> _customerActions(BuildContext context, Customer c) async {
    Haptics.tap();
    final choice = await showLedgerSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: Theme.of(ctx).cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SheetHandle(),
              const SizedBox(height: 8),
              ListTile(
                leading: Icon(
                  Icons.call_received_rounded,
                  color: SemanticColors.of(context).receivable,
                ),
                title: Text('Receive from customer'.tr),
                onTap: () => Navigator.pop(ctx, 'r'),
              ),
              ListTile(
                leading: Icon(
                  Icons.call_made_rounded,
                  color: SemanticColors.of(context).expense,
                ),
                title: Text('Pay customer'.tr),
                onTap: () => Navigator.pop(ctx, 'p'),
              ),
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: Text('Edit'.tr),
                onTap: () => Navigator.pop(ctx, 'e'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'r') {
      await showPaymentSheet(context, customer: c, isReceive: true);
    } else if (choice == 'p') {
      await showPaymentSheet(context, customer: c);
    } else if (choice == 'e' && context.mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => ContactEditPage(existing: c)),
      );
    }
  }

  void _clearSearchAndFilters() {
    _searchDebouncer.cancel();
    _searchController.clear();
    setState(() {
      _q = '';
      _filter = _Filter.all;
      _sort = _CustomerSort.urgency;
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final balances = repo.balancesMap();

    final query = Fmt.normalizeDigits(_q.trim().toLowerCase());
    final queryDigits = query.replaceAll(_nonDigitRe, '');
    final isPhoneQuery = _phoneQueryRe.hasMatch(query);
    final matchingCustomers = query.isEmpty
        ? repo.activeCustomers
        : repo.activeCustomers.where((c) {
            final matchesName = c.name.toLowerCase().contains(query);
            if (matchesName) return true;
            final normalizedPhone = Fmt.normalizeDigits(c.phone)
                .replaceAll(_nonDigitRe, '');
            return Fmt.normalizeDigits(c.phone.toLowerCase()).contains(query) ||
                (isPhoneQuery &&
                    queryDigits.isNotEmpty &&
                    normalizedPhone.contains(queryDigits));
          }).toList();

    final debtorCustomers = matchingCustomers
        .where((c) => (balances[c.id] ?? 0) > 0.5)
        .toList();
    final creditorCustomers = matchingCustomers
        .where((c) => (balances[c.id] ?? 0) < -0.5)
        .toList();
    final totalDebt = debtorCustomers.fold<double>(
      0,
      (sum, c) => sum + (balances[c.id] ?? 0),
    );
    final totalCredit = creditorCustomers.fold<double>(
      0,
      (sum, c) => sum + (balances[c.id] ?? 0).abs(),
    );

    int? daysLeftOf(Customer c) {
      final subs = repo.subsOfCustomer(c.id);
      return subs.isEmpty ? null : Ledger.daysLeft(subs.first);
    }

    bool promiseDue(Customer c) =>
        (balances[c.id] ?? 0) > 0.5 &&
        c.paymentPromiseDate != null &&
        !J.dateOnly(c.paymentPromiseDate!).isAfter(J.today);

    int urgencyCompare(Customer a, Customer b) {
      final rankA = Ledger.urgencyRank(
        balance: balances[a.id] ?? 0,
        daysLeft: daysLeftOf(a),
        reminderDays: repo.settings.reminderDays,
      );
      final rankB = Ledger.urgencyRank(
        balance: balances[b.id] ?? 0,
        daysLeft: daysLeftOf(b),
        reminderDays: repo.settings.reminderDays,
      );
      if (rankA != rankB) return rankA.compareTo(rankB);
      // A promise that came due jumps its own rank.
      final dueA = promiseDue(a), dueB = promiseDue(b);
      if (dueA != dueB) return dueA ? -1 : 1;
      if (rankA <= 1) {
        final byDebt = (balances[b.id] ?? 0).compareTo(balances[a.id] ?? 0);
        if (byDebt != 0) return byDebt;
      }
      final daysA = daysLeftOf(a), daysB = daysLeftOf(b);
      if (daysA != null && daysB != null && daysA != daysB) {
        return daysA.compareTo(daysB);
      }
      return a.name.compareTo(b.name);
    }

    var list = List<Customer>.from(matchingCustomers);
    if (_filter == _Filter.debtors) {
      list = List<Customer>.from(debtorCustomers);
    } else if (_filter == _Filter.creditors) {
      list = List<Customer>.from(creditorCustomers);
    }
    switch (_sort) {
      case _CustomerSort.urgency:
        list.sort(urgencyCompare);
      case _CustomerSort.name:
        list.sort((a, b) => a.name.compareTo(b.name));
      case _CustomerSort.highestDebt:
        list.sort(
          (a, b) => (balances[b.id] ?? 0).compareTo(balances[a.id] ?? 0),
        );
      case _CustomerSort.nearestExpiry:
        list.sort((a, b) {
          final daysA = daysLeftOf(a), daysB = daysLeftOf(b);
          if (daysA == null && daysB == null) {
            return a.name.compareTo(b.name);
          }
          if (daysA == null) return 1;
          if (daysB == null) return -1;
          return daysA.compareTo(daysB);
        });
    }

    // «امروز» line: only when something actually needs attention today.
    final duePromises = repo.activeCustomers.where(promiseDue).length;
    final expiringToday = repo.activeCustomers.where((c) {
      final days = daysLeftOf(c);
      return days != null && days >= 0 && days <= repo.settings.reminderDays;
    }).length;

    final isInitialEmpty = _q.isEmpty && _filter == _Filter.all;
    final noSavedCustomers = repo.customers.isEmpty;
    final emptyTitle = isInitialEmpty
        ? (noSavedCustomers ? 'No customers yet' : 'No active customers')
        : 'No items found';
    final emptyText = isInitialEmpty
        ? (noSavedCustomers
              ? 'Add each customer once to keep their sales, balances, and renewals together.'
              : 'All saved customers are archived.')
        : 'Try a different search or filter.';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: SearchField(
                      controller: _searchController,
                      hint: 'Search name or phone...',
                      onChanged: _onSearchChanged,
                    ),
                  ),
                  const SizedBox(width: Insets.sm),
                  FilterToggleButton(
                    activeCount:
                        (_filter == _Filter.all ? 0 : 1) +
                        (_sort == _CustomerSort.urgency ? 0 : 1),
                    expanded: _filtersOpen,
                    onPressed: () =>
                        setState(() => _filtersOpen = !_filtersOpen),
                  ),
                ],
              ),
              if (repo.activeCustomers.isNotEmpty) ...[
                const SizedBox(height: 8),
                // No IntrinsicHeight: its intrinsic estimate
                // under-measures the two text lines and squeezed
                // the pill Column into a bottom overflow. Both
                // pills share the same two-line structure and
                // min-height, so they stay equal without it.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _SummaryBalancePill(
                        label: 'Debtors'.tr,
                        count: debtorCustomers.length,
                        amount: totalDebt,
                        color: SemanticColors.of(context).expense,
                        selected: _filter == _Filter.debtors,
                        onTap: () => setState(() {
                          _filter = _filter == _Filter.debtors
                              ? _Filter.all
                              : _Filter.debtors;
                        }),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _SummaryBalancePill(
                        label: 'Creditors'.tr,
                        count: creditorCustomers.length,
                        amount: totalCredit,
                        color: SemanticColors.of(context).info,
                        selected: _filter == _Filter.creditors,
                        onTap: () => setState(() {
                          _filter = _filter == _Filter.creditors
                              ? _Filter.all
                              : _Filter.creditors;
                        }),
                      ),
                    ),
                  ],
                ),
              ],
              if (duePromises > 0 || expiringToday > 0) ...[
                const SizedBox(height: 8),
                Container(
                  key: const ValueKey('customers_today_line'),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: SemanticColors.of(
                      context,
                    ).expense.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(Radii.field),
                    border: Border.all(
                      color: SemanticColors.of(
                        context,
                      ).expense.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Text(
                    'Today: {parts}'.trArgs({
                      'parts': [
                        if (duePromises > 0)
                          '{count} payment promises due'.trArgs({
                            'count': Fmt.number(duePromises),
                          }),
                        if (expiringToday > 0)
                          '{count} subscriptions expiring'.trArgs({
                            'count': Fmt.number(expiringToday),
                          }),
                      ].join(' • '),
                    }),
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      fontWeight: FontWeight.w700,
                      color: SemanticColors.of(context).expense,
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
                            _panelLabel(context, 'Filter'),
                            Wrap(
                              spacing: Insets.sm,
                              runSpacing: Insets.xs,
                              children: [
                                _chip(
                                  'All',
                                  _Filter.all,
                                  matchingCustomers.length,
                                ),
                                _chip(
                                  'Debtors',
                                  _Filter.debtors,
                                  debtorCustomers.length,
                                ),
                                _chip(
                                  'Creditors',
                                  _Filter.creditors,
                                  creditorCustomers.length,
                                ),
                              ],
                            ),
                            const SizedBox(height: Insets.xs),
                            _panelLabel(context, 'Sort by'),
                            Wrap(
                              spacing: Insets.sm,
                              runSpacing: Insets.xs,
                              children: [
                                _sortPill('By urgency', _CustomerSort.urgency),
                                _sortPill('By name', _CustomerSort.name),
                                _sortPill(
                                  'Highest debt',
                                  _CustomerSort.highestDebt,
                                ),
                                _sortPill(
                                  'Nearest expiry',
                                  _CustomerSort.nearestExpiry,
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
        Expanded(
          child: list.isEmpty
              ? EmptyState(
                  onRefresh: () => repo.refreshAll(),
                  icon: Icons.people_outline_rounded,
                  title: emptyTitle,
                  text: emptyText,
                  actionLabel: isInitialEmpty
                      ? 'Add customer'
                      : 'Clear search and filters',
                  onAction: isInitialEmpty
                      ? () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const ContactEditPage(),
                          ),
                        )
                      : _clearSearchAndFilters,
                )
              : RefreshIndicator(
                  onRefresh: () => repo.refreshAll(),
                  color: Theme.of(context).colorScheme.primary,
                  child: ListView.separated(
                    controller: widget.controller,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 132),
                    // ignore: deprecated_member_use
                    cacheExtent: 600,
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final c = list[i];
                      final balance = balances[c.id] ?? 0;
                      final subs = repo.subsOfCustomer(c.id);
                      final latest = subs.isEmpty ? null : subs.first;
                      final isDebtor = balance > 0.5;
                      final promiseDueRow =
                          isDebtor &&
                          c.paymentPromiseDate != null &&
                          !J.dateOnly(
                            c.paymentPromiseDate!,
                          ).isAfter(J.today);
                      // Swiping a row is a shortcut, never a delete: the row
                      // snaps back and the payment sheet opens instead.
                      return EnterMotion(
                        index: i,
                        child: RepaintBoundary(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(Radii.card),
                            child: Dismissible(
                            key: ValueKey('customer-swipe-${c.id}'),
                            direction: DismissDirection.horizontal,
                            // A shortcut, not a full dismiss: a short swipe is
                            // enough, because the row is not going anywhere.
                            dismissThresholds: const {
                              // The keys are the resolved directions, not
                              // [DismissDirection.horizontal].
                              DismissDirection.startToEnd: 0.25,
                              DismissDirection.endToStart: 0.25,
                            },
                            background: SwipeHint(
                              icon: Icons.south_west_rounded,
                              label: 'Receive',
                              color: SemanticColors.of(context).revenue,
                              alignment: AlignmentDirectional.centerStart,
                              borderRadius: BorderRadius.circular(Radii.card),
                            ),
                            secondaryBackground: SwipeHint(
                              icon: isDebtor
                                  ? Icons.send_rounded
                                  : Icons.north_east_rounded,
                              label: isDebtor
                                  ? 'Remind on Telegram'
                                  : 'Payment',
                              color: isDebtor
                                  ? SemanticColors.of(context).info
                                  : SemanticColors.of(context).expense,
                              alignment: AlignmentDirectional.centerEnd,
                              borderRadius: BorderRadius.circular(Radii.card),
                            ),
                            confirmDismiss: (direction) {
                              Haptics.tap();
                              final isReceive =
                                  direction == DismissDirection.startToEnd;
                              // Snap the row home first: awaiting the sheet here
                              // would leave the row slid off-screen behind the
                              // sheet's translucent barrier the whole time it is
                              // open.
                              afterSwipeSnapBack(
                                context,
                                () => isReceive
                                    ? showPaymentSheet(
                                        context,
                                        customer: c,
                                        isReceive: true,
                                      )
                                    : isDebtor
                                    ? sendTelegramReminder(
                                        context,
                                        c,
                                        balance,
                                      )
                                    : showPaymentSheet(
                                        context,
                                        customer: c,
                                        isReceive: false,
                                      ),
                              );
                              return Future.value(false);
                            },
                            // Screen-reader path to the swipe shortcuts:
                            // custom actions on the row, no gesture needed.
                            child: Semantics(
                              customSemanticsActions: {
                                CustomSemanticsAction(
                                  label: 'Receive'.tr,
                                ): () => showPaymentSheet(
                                  context,
                                  customer: c,
                                  isReceive: true,
                                ),
                                CustomSemanticsAction(
                                  label: isDebtor
                                      ? 'Remind on Telegram'.tr
                                      : 'Payment'.tr,
                                ): () => isDebtor
                                    ? sendTelegramReminder(
                                        context,
                                        c,
                                        balance,
                                      )
                                    : showPaymentSheet(
                                        context,
                                        customer: c,
                                        isReceive: false,
                                      ),
                              },
                              child: CardBox(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        CustomerDetailPage(customer: c),
                                  ),
                                ),
                                // Long-press: the money shortcuts without opening the
                                // detail page first.
                                onLongPress: () => _customerActions(context, c),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minHeight: 44,
                                  ),
                                  child: Row(
                                  children: [
                                    CustomerAvatar(name: c.name),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            c.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: FontSizes.body,
                                              fontWeight: FontWeight.w700,
                                              color: onSurface,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          // One consistent subtitle for
                                          // everyone: plan + relative
                                          // expiry, or «بدون اشتراک».
                                          // Phone lives in the detail page;
                                          // mixing it in here made rows
                                          // incomparable at a glance.
                                          SizedBox(
                                            width: double.infinity,
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              alignment: AlignmentDirectional
                                                  .centerStart,
                                              child: Text(
                                                latest == null
                                                    ? 'No subscription'.tr
                                                    : '${latest.planName.tr} • ${Fmt.relativeExpiry(Ledger.daysLeft(latest))}',
                                                key: const ValueKey(
                                                  'customer_subtitle',
                                                ),
                                                maxLines: 1,
                                                softWrap: false,
                                                style: TextStyle(
                                                  fontSize: FontSizes.caption,
                                                  color: onSurface.withValues(
                                                    alpha: 0.68,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          if (promiseDueRow) ...[
                                            const SizedBox(height: 4),
                                            TagChip(
                                              J.sameDay(
                                                    c.paymentPromiseDate!,
                                                    J.today,
                                                  )
                                                  ? 'Promise due today'
                                                  : 'Promise overdue',
                                              color: SemanticColors.of(
                                                context,
                                              ).expense,
                                              dense: true,
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    // Fixed balance column: amounts and
                                    // تسویه‌شده/بدهکار align down the list
                                    // instead of drifting with name length.
                                    SizedBox(
                                      width: 84,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                      children: [
                                        balance.abs() < 1
                                            ? Text(
                                                'Settled'.tr,
                                                maxLines: 1,
                                                softWrap: false,
                                                style: TextStyle(
                                                  fontSize: FontSizes.body,
                                                  fontWeight: FontWeight.w700,
                                                  color: onSurface.withValues(
                                                    alpha: 0.45,
                                                  ),
                                                ),
                                              )
                                            : CopyMoney(
                                                value: balance,
                                                child: FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  child: Text(
                                                  Money.text(
                                                    balance.abs(),
                                                    withSymbol: false,
                                                  ),
                                                  style: TextStyle(
                                                    fontSize: FontSizes.body,
                                                    fontWeight: FontWeight.w700,
                                                    color: balance > 0
                                                        ? SemanticColors.of(
                                                            context,
                                                          ).expense
                                                        : SemanticColors.of(
                                                            context,
                                                          ).info,
                                                  ),
                                                  ),
                                                ),
                                              ),
                                        if (balance.abs() >= 1)
                                          Text(
                                            balance > 0
                                                ? 'Debtor'.tr
                                                : 'Creditor'.tr,
                                            style: TextStyle(
                                              fontSize: FontSizes.caption,
                                              fontWeight: FontWeight.w700,
                                              color: balance > 0
                                                  ? SemanticColors.of(context)
                                                        .expense
                                                  : SemanticColors.of(context)
                                                        .info,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  ),
                                ),
                              ),
                            ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _chip(String label, _Filter value, int? count) {
    final selected = _filter == value;
    return AppChoiceChip(
      selected: selected,
      onSelected: (_) => setState(() => _filter = value),
      label: Text(
        count == null ? label.tr : '${label.tr} (${Fmt.number(count)})',
      ),
      showCheckmark: false,
    );
  }

  Widget _panelLabel(BuildContext context, String label) => Padding(
    padding: const EdgeInsets.only(bottom: Insets.xs),
    child: Text(
      label.tr,
      style: TextStyle(
        fontSize: FontSizes.caption,
        fontWeight: FontWeight.w700,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
      ),
    ),
  );

  Widget _sortPill(String label, _CustomerSort value) {
    return AppChoiceChip(
      selected: _sort == value,
      onSelected: (_) => setState(() => _sort = value),
      label: Text(label.tr),
      showCheckmark: false,
    );
  }
}

class _SummaryBalancePill extends StatelessWidget {
  const _SummaryBalancePill({
    required this.label,
    required this.count,
    required this.amount,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final double amount;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  /// Compact amount with the number forced LTR (like the donut
  /// centre): inside RTL text «۱۳·۰۶ میلیون» rendered reversed as
  /// «۰۶·۱۳». Number and unit are separate texts; the row order
  /// keeps the Persian reading (number first, then unit).
  Widget _summaryAmount(BuildContext context) {
    final text = Fmt.compactMoney(amount, symbol: '').trim();
    final split = text.indexOf(' ');
    final number = split < 0 ? text : text.substring(0, split);
    final unit = split < 0 ? '' : text.substring(split + 1);
    final style = TextStyle(
      fontSize: FontSizes.title,
      height: 1.3,
      fontWeight: FontWeight.w800,
      color: color,
    );
    // FittedBox: at narrow width / large text the number+unit row
    // is wider than half the screen and overflowed the pill.
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Directionality(
          textDirection: TextDirection.ltr,
          // The middle-dot decimal vanished at this size on the phone
          // («۱۳·۰۷» read as «۱۳۰۷»); render the separator larger.
          child: RichText(
            key: ValueKey('customer_summary_amount_$label'),
            textDirection: TextDirection.ltr,
            maxLines: 1,
            softWrap: false,
            text: TextSpan(
              style: style,
              children: [
                for (var i = 0; i < number.split('·').length; i++) ...[
                  if (i > 0)
                    TextSpan(
                      text: '·',
                      style: style.copyWith(
                        fontSize: FontSizes.display,
                        height: 1,
                      ),
                    ),
                  TextSpan(text: number.split('·')[i]),
                ],
              ],
            ),
          ),
        ),
        if (unit.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text(unit, maxLines: 1, softWrap: false, style: style),
        ],
      ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: '$label (${Fmt.number(count)})',
      hint: 'Tap to filter'.tr,
      child: InkWell(
        key: ValueKey('customer_summary_$label'),
        borderRadius: BorderRadius.circular(Radii.field),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 68),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.13)
                : color.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(Radii.field),
            border: Border.all(
              color: selected
                  ? color.withValues(alpha: 0.45)
                  : color.withValues(alpha: 0.18),
              width: selected ? 1.2 : 1.0,
            ),
          ),
          // Two lines: label + count, then the compact amount in
          // full («۱۲·۷ میلیون»). One line truncated the count to
          // «(۲۵...)» on the phone.
          // Centred both lines: start-aligned text hugged the right
          // edge and left the card's left half empty on the phone.
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '$label (${Fmt.number(count)})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                        color: onSurface.withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              _summaryAmount(context),
            ],
          ),
        ),
      ),
    );
  }
}
