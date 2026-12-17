import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/backup.dart';
import '../core/csv_export.dart';
import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../data/ledger.dart';
import '../data/models.dart';
import '../data/pdf_service.dart';
import '../data/repository.dart';
import 'design.dart';
import 'forms/balance_adjustment_sheet.dart';
import 'forms/contact_edit_page.dart';
import 'forms/payment_sheet.dart';
import 'forms/sell_subscription_page.dart';
import 'forms/transaction_edit_page.dart';
import 'widgets/txn_actions.dart';
import 'widgets/widgets.dart';

/// Calm customer detail (approved mockup): identity + account status +
/// three main actions + current subscription first; history, previous
/// subscriptions and the 12-month summary stay in closed collapsibles.
/// Every former feature remains reachable — secondary actions live in
/// the header overflow, per-subscription actions in its own overflow.
class CustomerDetailPage extends StatelessWidget {
  const CustomerDetailPage({super.key, required this.customer});

  final Customer customer;

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final c = repo.customerById(customer.id) ?? customer;
    final balance = repo.balanceOf(c);
    final subs = repo.subsOfCustomer(c.id);
    final txns = repo.txnsOfCustomer(c.id);
    final semantic = SemanticColors.of(context);

    final supersededIds = Ledger.supersededIds(subs);
    final current = subs
        .where((s) => !supersededIds.contains(s.id))
        .firstOrNull;
    final previous = subs.where((s) => s.id != current?.id).toList();

    final monthStart = J.startOfMonth(J.addMonths(DateTime.now(), -11));
    final summary = Ledger.summarize(
      repo.transactions,
      from: monthStart,
      customerId: c.id,
    );
    final currencyTotals = Ledger.customerCurrencyTotals(
      c,
      repo.businessTxns,
      baseCurrency: repo.settings.baseCurrency,
    );

    final settled = balance.abs() < 1;
    final debtor = !settled && balance > 0;
    // Status colour carries the state (approved debtor mockup):
    // debtor rose, settled green, creditor blue — tint + pill + hero
    // amount all speak the same semantic colour.
    final balanceColor = settled
        ? semantic.revenue
        : debtor
        ? semantic.expense
        : semantic.info;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // Filled pill foreground, AA on its fill in both themes: the
    // debtor fill is the deep danger red (white text); settled /
    // creditor fills are the accent itself, deep in light (white
    // text) and light in dark (dark text).
    final pillFill = debtor ? semantic.dangerFill : balanceColor;
    final pillInk = debtor
        ? semantic.onDangerFill
        : isDark
        ? semantic.background
        : semantic.onDangerFill;
    Color tint(double alpha) =>
        Color.alphaBlend(balanceColor.withValues(alpha: alpha), semantic.card);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            CustomerAvatar(name: c.name, radius: 20),
            const SizedBox(width: Insets.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    c.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: FontSizes.title,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    _headerStatus(context, repo, current),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      color: semantic.muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [_headerMenu(context, repo, c, balance, subs, txns)],
      ),
      body: RepaintBoundary(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
          children: [
            // ---------- Account status ----------
            // Soft state tint + border + subtle shadow, status pill,
            // hero amount, plain caption — the state reads from the
            // card colour before any number is read.
            // Tapping the card corrects the balance (same sheet as
            // the header overflow item).
            Semantics(
              button: true,
              label: 'Balance adjustment'.tr,
              child: InkWell(
                key: const ValueKey('customer_status_card_tap'),
                borderRadius: BorderRadius.circular(Radii.card),
                onTap: () =>
                    showBalanceAdjustmentSheet(context, customer: c),
                child: Container(
                  key: const ValueKey('customer_status_card'),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: AlignmentDirectional.topStart,
                      end: AlignmentDirectional.bottomEnd,
                      colors: [
                        tint(isDark ? 0.16 : 0.10),
                        tint(isDark ? 0.08 : 0.04),
                      ],
                    ),
                    border: Border.all(
                      color: balanceColor.withValues(alpha: 0.45),
                      width: 1.2,
                    ),
                    borderRadius: BorderRadius.circular(Radii.card),
                    boxShadow: [
                      BoxShadow(
                        color: balanceColor.withValues(alpha: 0.14),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Account status'.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: semantic.muted,
                              ),
                            ),
                          ),
                          const SizedBox(width: Insets.sm),
                          Semantics(
                            label: settled
                                ? 'Settled'.tr
                                : debtor
                                ? 'Debtor'.tr
                                : 'Creditor'.tr,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: pillFill,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                settled
                                    ? 'Settled'.tr
                                    : debtor
                                    ? 'Debtor'.tr
                                    : 'Creditor'.tr,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: FontSizes.caption,
                                  fontWeight: FontWeight.w800,
                                  color: pillInk,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: Insets.sm),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: CopyMoney(
                          value: balance,
                          child: MoneyText(
                            balance.abs(),
                            key: const ValueKey('customer_hero_amount'),
                            style: TextStyle(
                              fontSize: FontSizes.display,
                              fontWeight: FontWeight.w900,
                              color: balanceColor,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: Insets.xs),
                      Text(
                        settled
                            ? 'No outstanding balance'.tr
                            : debtor
                            ? 'Customer debt balance'.tr
                            : 'Amount owed to you'.tr,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          color: semantic.muted,
                        ),
                      ),
                      const SizedBox(height: Insets.sm),
                      // The whole card opens the balance-correction sheet;
                      // this row is the visible affordance for that tap.
                      Row(
                        children: [
                          Icon(
                            Icons.tune_rounded,
                            size: 15,
                            color: semantic.muted,
                          ),
                          const SizedBox(width: Insets.xs),
                          Flexible(
                            child: Text(
                              'Balance adjustment'.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: semantic.muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                      // Breakdown only when it says something new: with a
                      // single currency it just repeats the hero amount.
                      if (currencyTotals.length > 1) ...[
                        const SizedBox(height: Insets.md),
                        Divider(
                          color: balanceColor.withValues(alpha: 0.25),
                          height: 1,
                        ),
                        const SizedBox(height: Insets.sm),
                        Text(
                          'By currency'.tr,
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            color: semantic.muted,
                          ),
                        ),
                        const SizedBox(height: Insets.xs),
                        Wrap(
                          spacing: Insets.sm,
                          runSpacing: 6,
                          children: currencyTotals.entries
                              .map(
                                (e) => TagChip(
                                  '{amount} {status}'.trArgs({
                                    'amount': Money.text(e.value, currency: e.key),
                                    'status': e.value >= 0
                                        ? 'Debtor'.tr
                                        : 'Creditor'.tr,
                                  }),
                                  color: e.value >= 0
                                      ? semantic.expense
                                      : semantic.info,
                                  dense: true,
                                ),
                              )
                              .toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: Insets.md),

            // ---------- Main actions ----------
            // Renew only exists when there is a subscription to renew.
            // Without one: debtor gets a wider «دریافت بدهی» primary
            // + sell; settled/creditor gets sell primary + receive.
            _actionsRow(context, c, current, debtor: debtor),

            if (c.note.isNotEmpty) ...[
              const SizedBox(height: Insets.md),
              CardBox(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.notes_rounded,
                      size: 17,
                      color: semantic.muted,
                    ),
                    const SizedBox(width: Insets.sm),
                    Expanded(
                      child: Text(
                        c.note,
                        style: const TextStyle(fontSize: FontSizes.caption),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // ---------- Current subscription ----------
            // Hidden entirely without one: the header already says
            // «بدون اشتراک»; an empty card only lengthens the page.
            if (current != null) ...[
              const SectionTitle('Current subscription'),
              _subscriptionCard(
                context,
                repo,
                current,
                isCurrent: true,
                isSuperseded: false,
              ),
              const SizedBox(height: Insets.md),
            ],

            // ---------- Collapsed history ----------
            // Empty history sections are hidden entirely (a «۰ مورد»
            // card that opens to «نیست» is pure clutter); the summary
            // always shows, its zeros are real information.
            if (previous.isNotEmpty) ...[
              CollapsibleCard(
                key: const ValueKey('customer_previous_subs'),
                title: 'Previous subscriptions',
                icon: Icons.history_rounded,
                summary: _countSummary(context, previous.length),
                headerPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
                bodyPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: Column(
                  children: [
                        for (var i = 0; i < previous.length; i++) ...[
                          if (i > 0) const SizedBox(height: Insets.sm),
                          _subscriptionCard(
                            context,
                            repo,
                            previous[i],
                            isCurrent: false,
                            isSuperseded: supersededIds.contains(
                              previous[i].id,
                            ),
                            embedded: true,
                          ),
                        ],
                      ],
                    ),
              ),
              const SizedBox(height: Insets.sm),
            ],
            if (txns.isNotEmpty) ...[
              CollapsibleCard(
                key: const ValueKey('customer_transactions'),
                title: 'Transactions',
                icon: Icons.receipt_long_outlined,
                summary: _countSummary(context, txns.length),
                headerPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
                bodyPadding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                child: Column(
                  children: [
                        for (var i = 0; i < txns.length; i++) ...[
                          SwipeActions(
                            actions: txnSwipeActions(context, txns[i], repo),
                            child: TxnTile(
                              txn: txns[i],
                              categoryName: repo.categoryName(
                                txns[i].categoryId,
                              ),
                              showCustomer: false,
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) =>
                                      TransactionEditPage(existing: txns[i]),
                                ),
                              ),
                            ),
                          ),
                          if (i != txns.length - 1)
                            Divider(
                              height: 1,
                              color: Theme.of(context).dividerColor,
                            ),
                        ],
                      ],
                    ),
              ),
              const SizedBox(height: Insets.sm),
            ],
            CollapsibleCard(
              key: const ValueKey('customer_summary_12m'),
              title: '12-month summary',
              icon: Icons.insights_rounded,
              headerPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
              bodyPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                children: [
                  InfoRow(
                    'Total purchases',
                    MoneyText(summary.sales, withSymbol: true),
                  ),
                  InfoRow('Total received', MoneyText(summary.received)),
                  InfoRow(
                    'Transactions',
                    Text(Fmt.number(summary.txnCount)),
                  ),
                ],
              ),
            ),

            const SizedBox(height: Insets.md),
            Center(
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, Taps.minHeight),
                ),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TransactionEditPage(
                      initialKind: TxnKind.receive,
                      customer: c,
                    ),
                  ),
                ),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text('Manual transaction'.tr),
              ),
            ),
          ],
        ),
      ),
    );
  }


  Widget _actionsRow(
    BuildContext context,
    Customer c,
    Subscription? current, {
    required bool debtor,
  }) {
    Widget receive({required bool primary, required bool debt}) {
      final label = Text(
        (debt ? 'Receive debt' : 'Receive').tr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
      final style = FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(Taps.minHeight),
      );
      return primary
          ? FilledButton.icon(
              key: const ValueKey('customer_receive_action'),
              style: style,
              onPressed: () => showPaymentSheet(context, customer: c),
              icon: const Icon(Icons.call_received_rounded, size: 18),
              label: label,
            )
          : FilledButton.tonalIcon(
              key: const ValueKey('customer_receive_action'),
              style: style,
              onPressed: () => showPaymentSheet(context, customer: c),
              icon: const Icon(Icons.call_received_rounded, size: 18),
              label: label,
            );
    }

    Widget sell({required bool primary, required bool longLabel}) {
      final label = Text(
        (longLabel ? 'Sell subscription' : 'Sale').tr,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
      final style = FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(Taps.minHeight),
      );
      void open() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SellSubscriptionPage(contact: c)),
      );
      return primary
          ? FilledButton.icon(
              key: const ValueKey('customer_sell_action'),
              style: style,
              onPressed: open,
              icon: const Icon(Icons.local_offer_outlined, size: 18),
              label: label,
            )
          : FilledButton.tonalIcon(
              key: const ValueKey('customer_sell_action'),
              style: style,
              onPressed: open,
              icon: const Icon(Icons.local_offer_outlined, size: 18),
              label: label,
            );
    }

    if (current != null) {
      return Row(
        children: [
          Expanded(child: receive(primary: true, debt: false)),
          const SizedBox(width: Insets.sm),
          Expanded(child: sell(primary: false, longLabel: false)),
          const SizedBox(width: Insets.sm),
          Expanded(
            child: OutlinedButton.icon(
              key: const ValueKey('customer_renew_action'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(Taps.minHeight),
              ),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SellSubscriptionPage(renewFrom: current),
                ),
              ),
              icon: const Icon(Icons.autorenew_rounded, size: 18),
              label: Text(
                'Renew'.tr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      );
    }
    // No subscription: the meaningful action leads, wider (13:10).
    return Row(
      children: [
        Expanded(
          flex: 13,
          child: debtor
              ? receive(primary: true, debt: true)
              : sell(primary: true, longLabel: true),
        ),
        const SizedBox(width: Insets.sm),
        Expanded(
          flex: 10,
          child: debtor
              ? sell(primary: false, longLabel: true)
              : receive(primary: false, debt: false),
        ),
      ],
    );
  }

  String _headerStatus(
    BuildContext context,
    AppRepository repo,
    Subscription? current,
  ) {
    if (current == null) return 'No subscription'.tr;
    final status = Ledger.subStatus(
      current,
      reminderDays: repo.settings.reminderDays,
    );
    if (status == SubStatus.expired) {
      return '${'Expired'.tr} • ${J.d(current.endDate)}';
    }
    return '${'Active subscription'.tr} • '
        '${Fmt.expiryLabel(Ledger.daysLeft(current))}';
  }

  Widget _countSummary(BuildContext context, int count) => Text(
    '{count} items'.trArgs({'count': Fmt.number(count)}),
    style: TextStyle(
      fontSize: FontSizes.caption,
      color: SemanticColors.of(context).muted,
    ),
  );

  Widget _headerMenu(
    BuildContext context,
    AppRepository repo,
    Customer c,
    double balance,
    List<Subscription> subs,
    List<Txn> txns,
  ) {
    final semantic = SemanticColors.of(context);
    PopupMenuItem<String> item(
      String value,
      IconData icon,
      String label, {
      Color? color,
    }) => PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(width: Insets.md),
          // Popup menus cap their width; a long label (or large text)
          // must wrap inside the row instead of overflowing it.
          Flexible(
            child: Text(label.tr, style: TextStyle(color: color)),
          ),
        ],
      ),
    );
    return PopupMenuButton<String>(
      key: const ValueKey('customer_header_menu'),
      tooltip: 'More'.tr,
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (v) async {
        switch (v) {
          case 'adjust':
            showBalanceAdjustmentSheet(context, customer: c);
          case 'edit':
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => ContactEditPage(existing: c)),
            );
          case 'call':
            launchUrl(Uri.parse('tel:${c.phone}'));
          case 'telegram':
            final uname = c.telegram.replaceAll('@', '');
            final uri = uname.isNotEmpty
                ? Uri.parse('https://t.me/$uname')
                : Uri.parse('https://wa.me/${c.phone}');
            await launchUrl(uri, mode: LaunchMode.externalApplication);
          case 'copy':
            final latestSub = subs.isEmpty ? null : subs.first;
            final lines = <String>[
              'Account statement • {date}'.trArgs({
                'date': J.d(DateTime.now()),
              }),
              '{name}\nBalance: {amount} {status}\nSubscriptions: {count}'
                  .trArgs({
                    'name': c.name,
                    'amount': Money.text(balance.abs()),
                    'status': balance.abs() < 1
                        ? 'Settled'.tr
                        : balance > 0
                        ? 'Debtor'.tr
                        : 'Creditor'.tr,
                    'count': subs.length,
                  }),
              if (latestSub != null)
                'Latest subscription: {plan} (until {date})'.trArgs({
                  'plan': latestSub.planName.tr,
                  'date': J.d(latestSub.endDate),
                }),
            ];
            Clipboard.setData(ClipboardData(text: lines.join('\n')));
            if (context.mounted) showSnack(context, 'Details copied');
          case 'statement':
            final bytes = await PdfService.buildCustomerStatement(
              repo: repo,
              customer: c,
              from: J.addMonths(DateTime.now(), -12),
              to: DateTime.now(),
            );
            final ok = await Backup.shareBytes(
              fileName:
                  'statement-${CsvExport.safeFileComponent(c.name)}-${CsvExport.fileDate(DateTime.now())}.pdf',
              bytes: bytes,
              mimeType: 'application/pdf',
            );
            if (ok && context.mounted) {
              showSnack(context, 'Statement created');
            }
          case 'delete':
            final ok = await confirmDialog(
              context,
              title: 'Delete customer'.tr,
              message:
                  'Delete customer "{name}" with {transactions} transactions and {subscriptions} subscriptions? This cannot be undone.'
                      .trArgs({
                        'name': c.name,
                        'transactions': txns.length,
                        'subscriptions': subs.length,
                      }),
              okLabel: 'Delete'.tr,
              danger: true,
            );
            if (!ok) return;
            await repo.deleteCustomer(c.id);
            if (context.mounted) Navigator.pop(context);
        }
      },
      itemBuilder: (_) => [
        item('adjust', Icons.tune_rounded, 'Balance adjustment'),
        item('edit', Icons.edit_outlined, 'Edit'),
        if (c.phone.isNotEmpty) item('call', Icons.call_rounded, 'Call'),
        if (c.telegram.isNotEmpty || c.phone.isNotEmpty)
          item('telegram', Icons.send_rounded, 'Message on Telegram'),
        item('copy', Icons.copy_rounded, 'Copy summary'),
        item('statement', Icons.picture_as_pdf_outlined, 'PDF statement'),
        item(
          'delete',
          Icons.delete_outline_rounded,
          'Delete customer',
          color: semantic.danger,
        ),
      ],
    );
  }

  Widget _subscriptionCard(
    BuildContext context,
    AppRepository repo,
    Subscription s, {
    required bool isCurrent,
    required bool isSuperseded,
    bool embedded = false,
  }) {
    final semantic = SemanticColors.of(context);
    final status = Ledger.subStatus(
      s,
      reminderDays: repo.settings.reminderDays,
    );
    final days = Ledger.daysLeft(s);
    final statusColor = status.colorIn(semantic);

    final totalDays = J.daysBetween(
      J.startOfDay(s.startDate),
      J.startOfDay(s.endDate),
    );
    final elapsed = J.daysBetween(
      J.startOfDay(s.startDate),
      J.startOfDay(DateTime.now()),
    );
    final progress = totalDays <= 0
        ? 1.0
        : (elapsed / totalDays).clamp(0.0, 1.0);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              // One line, auto-shrinking like the customers legend:
              // a long plan name must not wrap mid-phrase
              // («۱ ماهه نامحدود تک / کاربره»).
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  s.planName.tr,
                  key: isCurrent
                      ? const ValueKey('customer_current_plan_name')
                      : null,
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    fontSize: FontSizes.body,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Insets.sm),
            if (isSuperseded) ...[
              Flexible(
                child: TagChip(
                  'Renewed',
                  color: semantic.payable,
                  dense: true,
                ),
              ),
              const SizedBox(width: Insets.xs),
            ],
            Flexible(
              child: TagChip(
                status == SubStatus.expired
                    ? 'Expired'
                    : Fmt.expiryLabel(days),
                color: statusColor,
                dense: true,
              ),
            ),
            PopupMenuButton<String>(
              key: isCurrent
                  ? const ValueKey('customer_current_sub_menu')
                  : null,
              tooltip: 'More'.tr,
              icon: const Icon(Icons.more_vert_rounded, size: 20),
              constraints: const BoxConstraints(
                minWidth: Taps.icon,
                minHeight: Taps.icon,
              ),
              onSelected: (v) async {
                switch (v) {
                  case 'renew':
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SellSubscriptionPage(renewFrom: s),
                      ),
                    );
                  case 'edit':
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SellSubscriptionPage(existing: s),
                      ),
                    );
                  case 'delete':
                    final ok = await confirmDialog(
                      context,
                      title: 'Delete subscription'.tr,
                      message:
                          'Delete this subscription? (Financial transactions will remain.)'
                              .tr,
                      okLabel: 'Delete'.tr,
                      danger: true,
                    );
                    if (!ok) return;
                    await repo.deleteSubscription(s.id);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'renew', child: Text('Renew'.tr)),
                PopupMenuItem(
                  value: 'edit',
                  child: Text('Edit subscription'.tr),
                ),
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    'Delete'.tr,
                    style: TextStyle(color: semantic.danger),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: Insets.sm,
          runSpacing: Insets.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '{from} to {to}'.trArgs({
                'from': J.d(s.startDate),
                'to': J.d(s.endDate),
              }),
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: semantic.muted,
              ),
            ),
            Text('•', style: TextStyle(color: semantic.muted)),
            MoneyText(
              s.amount,
              currency: s.currency,
              style: const TextStyle(
                fontSize: FontSizes.caption,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (isCurrent) ...[
          const SizedBox(height: Insets.md),
          Semantics(
            label: Fmt.expiryLabel(days),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                color: statusColor,
                backgroundColor: semantic.border,
              ),
            ),
          ),
        ],
      ],
    );

    if (embedded) {
      return Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 14),
        decoration: BoxDecoration(
          border: Border.all(color: semantic.border),
          borderRadius: BorderRadius.circular(Radii.field),
        ),
        child: content,
      );
    }
    return CardBox(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 16),
      child: content,
    );
  }
}
