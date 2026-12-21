import 'package:material_ui/material_ui.dart';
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
import 'motion_kit.dart';
import 'widgets/date_picker.dart';
import 'widgets/reminder_actions.dart';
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
    final txns = customerTxnsCached(repo, c.id);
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
        ? semantic.settled
        : debtor
        ? semantic.debtor
        : semantic.creditor;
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
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    _headerStatus(context, repo, current),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: FontSizes.caption,
                      color: semantic.muted,
                    ),
                  ),
                  // The note («خانم آزادی») used to sit in its own
                  // unlabelled card mid-page; labelled, under the
                  // name, it reads as what it is and costs no card.
                  if (c.note.isNotEmpty)
                    Text(
                      'Note: {note}'.trArgs({'note': c.note}),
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
            // Not tappable: balance correction lives on its pill
            // button and in the header menu; a whole-card tap
            // fired by accident while scrolling.
            Container(
                  key: const ValueKey('customer_status_card'),
                  padding: const EdgeInsets.all(14),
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
                                  fontWeight: FontWeight.w700,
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
                              fontWeight: FontWeight.w700,
                              color: balanceColor,
                            ),
                          ),
                        ),
                      ),
                      // Debt age + last payment: the two facts that
                      // matter for collecting, shown only when the
                      // records actually prove them.
                      if (debtor) ...[
                        const SizedBox(height: Insets.xs),
                        Wrap(
                          spacing: Insets.md,
                          runSpacing: Insets.xs,
                          children: [
                            if (Ledger.debtSince(c, repo.businessTxns)
                                case final since?)
                              Text(
                                'Debt since {date}'.trArgs({
                                  'date': J.d(since),
                                }),
                                style: TextStyle(
                                  fontSize: FontSizes.caption,
                                  color: semantic.muted,
                                ),
                              ),
                            if (Ledger.lastPaymentDate(c, repo.businessTxns)
                                case final paid?)
                              Text(
                                'Last payment: {date}'.trArgs({
                                  'date': J.d(paid),
                                }),
                                style: TextStyle(
                                  fontSize: FontSizes.caption,
                                  color: semantic.muted,
                                ),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: Insets.sm),
                      // Clear pill buttons, not a faint hint row:
                      // balance correction and the payment promise.
                      Wrap(
                        spacing: Insets.sm,
                        runSpacing: Insets.xs,
                        children: [
                          OutlinedButton.icon(
                            key: const ValueKey('customer_adjust_pill'),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, Taps.minHeight),
                              foregroundColor: balanceColor,
                              side: BorderSide(color: balanceColor),
                            ),
                            onPressed: () => showBalanceAdjustmentSheet(
                              context,
                              customer: c,
                            ),
                            icon: const Icon(Icons.balance_rounded, size: 16),
                            label: Text('Balance adjustment'.tr),
                          ),
                          if (debtor)
                            OutlinedButton.icon(
                              key: const ValueKey('customer_promise_pill'),
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, Taps.minHeight),
                                ),
                              onPressed: () =>
                                  _promiseSheet(context, repo, c),
                              icon: const Icon(
                                Icons.event_rounded,
                                size: 16,
                              ),
                              label: Text(
                                c.paymentPromiseDate == null
                                    ? '${'Payment promise'.tr} +'
                                    : 'Promise: {date}'.trArgs({
                                        'date': J.d(c.paymentPromiseDate!),
                                      }),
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
                                      ? semantic.debtor
                                      : semantic.creditor,
                                  dense: true,
                                ),
                              )
                              .toList(),
                        ),
                      ],
                    ],
                  ),
            ),
            const SizedBox(height: Insets.md),

            // ---------- Main actions ----------
            // Renew only exists when there is a subscription to renew.
            // Without one: debtor gets a wider «دریافت بدهی» primary
            // + sell; settled/creditor gets sell primary + receive.
            _actionsRow(context, c, current, debtor: debtor, balance: balance),

            // ---------- Current subscription ----------
            // Hidden entirely without one: the header already says
            // «بدون اشتراک»; an empty card only lengthens the page.
            if (current != null) ...[
              SectionTitle(
                Ledger.daysLeft(current) < 0
                    ? 'Latest subscription'
                    : 'Current subscription',
              ),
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
                        // 12-month summary lives inside transactions:
                        // one card less on the page.
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                          child: Column(
                            key: const ValueKey('customer_summary_12m'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '12-month summary'.tr,
                                style: TextStyle(
                                  fontSize: FontSizes.caption,
                                  fontWeight: FontWeight.w700,
                                  color: semantic.muted,
                                ),
                              ),
                              InfoRow(
                                'Total purchases',
                                MoneyText(summary.sales, withSymbol: true),
                              ),
                              InfoRow(
                                'Total received',
                                MoneyText(summary.received),
                              ),
                              InfoRow(
                                'Transactions count',
                                Text(Fmt.number(summary.txnCount)),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          color: Theme.of(context).dividerColor,
                        ),
                        _CustomerTxnHistory(txns: txns, repo: repo),
                      ],
                    ),
              ),
              const SizedBox(height: Insets.sm),
            ],
          ],
        ),
      ),
    );
  }


  /// Payment-promise sheet: quick days, a date picker, or clear.
  Future<void> _promiseSheet(
    BuildContext context,
    AppRepository repo,
    Customer c,
  ) async {
    final choice = await showLedgerSheet<String>(
      context,
      builder: (ctx) => SafeArea(
        top: false,
        child: Container(
          key: const ValueKey('customer_promise_sheet'),
          decoration: BoxDecoration(
            color: Theme.of(ctx).cardColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(Radii.sheet),
            ),
          ),
          child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SheetHandle(),
              const SizedBox(height: Insets.sm),
              Text(
                'Payment promise'.tr,
                style: const TextStyle(
                  fontSize: FontSizes.title,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: Insets.md),
              Wrap(
                spacing: Insets.sm,
                runSpacing: Insets.sm,
                children: [
                  AppChoiceChip(
                    selected: false,
                    onSelected: (_) => Navigator.pop(ctx, 'tomorrow'),
                    label: Text('Tomorrow'.tr),
                    showCheckmark: false,
                  ),
                  AppChoiceChip(
                    selected: false,
                    onSelected: (_) => Navigator.pop(ctx, '3days'),
                    label: Text('In 3 days'.tr),
                    showCheckmark: false,
                  ),
                  AppChoiceChip(
                    selected: false,
                    onSelected: (_) => Navigator.pop(ctx, 'week'),
                    label: Text('Next week'.tr),
                    showCheckmark: false,
                  ),
                  AppChoiceChip(
                    selected: false,
                    onSelected: (_) => Navigator.pop(ctx, 'pick'),
                    label: Text('Pick a date'.tr),
                    showCheckmark: false,
                  ),
                  if (c.paymentPromiseDate != null)
                    AppChoiceChip(
                      selected: false,
                      onSelected: (_) => Navigator.pop(ctx, 'clear'),
                      label: Text('Clear promise'.tr),
                      showCheckmark: false,
                    ),
                ],
              ),
            ],
          ),
          ),
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    DateTime? day;
    switch (choice) {
      case 'tomorrow':
        day = J.addDays(J.today, 1);
      case '3days':
        day = J.addDays(J.today, 3);
      case 'week':
        day = J.addDays(J.today, 7);
      case 'pick':
        day = await showJalaliPicker(
          context,
          initial: c.paymentPromiseDate ?? J.addDays(J.today, 1),
          firstDate: J.today,
        );
        if (day == null) return;
      case 'clear':
        day = null;
    }
    await repo.setPaymentPromise(c, day);
  }

  Widget _actionsRow(
    BuildContext context,
    Customer c,
    Subscription? current, {
    required bool debtor,
    required double balance,
  }) {
    final style = FilledButton.styleFrom(
      minimumSize: const Size.fromHeight(Taps.minHeight),
      padding: const EdgeInsets.symmetric(horizontal: 8),
    );
    // Short visible label, full meaning for screen readers, and the
    // text shrinks instead of ellipsizing («دریاف…» on the phone).
    Widget actionLabel(String short, String full) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        short.tr,
        maxLines: 1,
        softWrap: false,
        semanticsLabel: full.tr,
      ),
    );
    Widget receive({required bool primary}) {
      final label = actionLabel(
        'Receive',
        debtor ? 'Receive debt' : 'Receive',
      );
      void open() => showPaymentSheet(context, customer: c);
      return primary
          ? FilledButton.icon(
              key: const ValueKey('customer_receive_action'),
              style: style,
              onPressed: open,
              icon: const Icon(Icons.call_received_rounded, size: 18),
              label: label,
            )
          : FilledButton.tonalIcon(
              key: const ValueKey('customer_receive_action'),
              style: style,
              onPressed: open,
              icon: const Icon(Icons.call_received_rounded, size: 18),
              label: label,
            );
    }

    Widget pay() => FilledButton.tonalIcon(
      key: const ValueKey('customer_pay_action'),
      style: style,
      onPressed: () =>
          showPaymentSheet(context, customer: c, isReceive: false),
      icon: const Icon(Icons.call_made_rounded, size: 18),
      label: actionLabel('Payment', 'Payment'),
    );

    Widget remind() => FilledButton.tonalIcon(
      key: const ValueKey('customer_remind_action'),
      style: style,
      onPressed: () => sendTelegramReminder(context, c, balance),
      icon: const Icon(Icons.send_rounded, size: 18),
      label: actionLabel('Remind', 'Remind on Telegram'),
    );

    Widget renew({required bool primary}) {
      void open() => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SellSubscriptionPage(renewFrom: current),
        ),
      );
      final label = actionLabel('Renew', 'Renew');
      return primary
          ? FilledButton.icon(
              key: const ValueKey('customer_renew_action'),
              style: style,
              onPressed: open,
              icon: const Icon(Icons.autorenew_rounded, size: 18),
              label: label,
            )
          : OutlinedButton.icon(
              key: const ValueKey('customer_renew_action'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(Taps.minHeight),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: open,
              icon: const Icon(Icons.autorenew_rounded, size: 18),
              label: label,
            );
    }

    Widget sell({required bool primary}) {
      void open() => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SellSubscriptionPage(contact: c)),
      );
      final label = actionLabel('Sell', 'Sell subscription');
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

    // Context hierarchy, no فروش beside an existing subscription
    // (تمدید is the same job): debtor leads with collecting, settled
    // with renewing/selling, creditor with paying them back.
    final creditor = balance < -0.5;
    final List<Widget> actions;
    if (current != null) {
      actions = debtor
          ? [receive(primary: true), remind(), renew(primary: false)]
          : creditor
          ? [pay(), renew(primary: true)]
          : [renew(primary: true), receive(primary: false)];
    } else {
      actions = debtor
          ? [receive(primary: true), remind(), sell(primary: false)]
          : creditor
          ? [pay(), sell(primary: true)]
          : [sell(primary: true), receive(primary: false)];
    }
    return Row(
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: Insets.sm),
          Expanded(child: actions[i]),
        ],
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
    final relative = Fmt.relativeExpiry(Ledger.daysLeft(current));
    // Near-expiry reads as its own status, not plain "active":
    // the header must warn before the chip below it does.
    return switch (status) {
      SubStatus.expired => '$relative • ${J.d(current.endDate)}',
      SubStatus.expiringSoon => '${'Expiring soon'.tr} • $relative',
      SubStatus.active => '${'Active subscription'.tr} • $relative',
    };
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
          case 'manual':
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TransactionEditPage(
                  initialKind: TxnKind.receive,
                  customer: c,
                ),
              ),
            );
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
            // deleteCustomer deletes the subscriptions but keeps the
            // transactions, unlinked, so closed months do not change.
            // Say that, with both-scope counts, instead of claiming
            // everything is deleted.
            final impact = repo.customerDeletionImpact(c.id);
            final ok = await confirmDialog(
              context,
              title: 'Delete customer'.tr,
              message:
                  'Delete customer "{name}"? Their {subscriptions} subscriptions will be deleted. Their {transactions} transactions will be kept and unlinked, so past profit and cash do not change. This cannot be undone.'
                      .trArgs({
                        'name': c.name,
                        'subscriptions': impact.subscriptions,
                        'transactions': impact.transactions,
                      }),
              okLabel: 'Delete'.tr,
              danger: true,
            );
            if (!ok || !context.mounted) return;
            final messenger = ScaffoldMessenger.of(context);
            final navigator = Navigator.of(context);
            await repo.deleteCustomer(c.id);
            navigator.pop();
            showMessengerSnack(
              messenger,
              impact.transactions > 0
                  ? 'Contact deleted. {count} transactions were kept.'
                        .trArgs({'count': impact.transactions})
                  : 'Contact deleted',
            );
        }
      },
      // Order by how often each is used; delete sits alone below a
      // divider. Manual transaction lives here now, not at page bottom.
      itemBuilder: (_) => [
        if (c.phone.isNotEmpty) item('call', Icons.call_rounded, 'Call'),
        if (c.telegram.isNotEmpty || c.phone.isNotEmpty)
          item('telegram', Icons.send_rounded, 'Message on Telegram'),
        item('edit', Icons.edit_outlined, 'Edit'),
        item('adjust', Icons.balance_rounded, 'Balance adjustment'),
        item('manual', Icons.add_rounded, 'Manual transaction'),
        item('copy', Icons.copy_rounded, 'Copy summary'),
        item('statement', Icons.picture_as_pdf_outlined, 'PDF statement'),
        const PopupMenuDivider(),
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
                    fontWeight: FontWeight.w700,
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
                Fmt.relativeExpiry(days),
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
        if (isCurrent && status != SubStatus.expired) ...[
          const SizedBox(height: Insets.md),
          Semantics(
            label: Fmt.relativeExpiry(days),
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

/// Per-customer business transactions, newest first, grouped in one pass
/// and cached on the transaction list itself. The repository replaces
/// that list on every change, so the cache can never go stale; it saves
/// a full-ledger filter on every rebuild of the detail page.
final Expando<Map<String, List<Txn>>> _txnsByCustomer = Expando();

@visibleForTesting
List<Txn> customerTxnsCached(AppRepository repo, String customerId) {
  final source = repo.businessTxns;
  final grouped = _txnsByCustomer[source] ??= () {
    final map = <String, List<Txn>>{};
    for (final t in source) {
      final id = t.customerId;
      if (id == null) continue;
      (map[id] ??= <Txn>[]).add(t);
    }
    for (final list in map.values) {
      list.sort((a, b) => b.date.compareTo(a.date));
    }
    return map;
  }();
  return List<Txn>.unmodifiable(grouped[customerId] ?? const <Txn>[]);
}

/// The customer's transaction rows, built a page at a time: a long-time
/// customer has hundreds of rows, and building (and, once the card is
/// open, mounting) every SwipeActions + TxnTile on each rebuild made the
/// page slow. «Show more» reveals the next page.
class _CustomerTxnHistory extends StatefulWidget {
  const _CustomerTxnHistory({required this.txns, required this.repo});

  final List<Txn> txns;
  final AppRepository repo;

  static const int pageSize = 30;

  @override
  State<_CustomerTxnHistory> createState() => _CustomerTxnHistoryState();
}

class _CustomerTxnHistoryState extends State<_CustomerTxnHistory> {
  int _shown = _CustomerTxnHistory.pageSize;

  @override
  Widget build(BuildContext context) {
    final txns = widget.txns;
    final repo = widget.repo;
    final count = txns.length < _shown ? txns.length : _shown;
    final divider = Divider(height: 1, color: Theme.of(context).dividerColor);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < count; i++) ...[
          SwipeActions(
            actions: txnSwipeActions(context, txns[i], repo),
            child: TxnTile(
              txn: txns[i],
              categoryName: repo.categoryName(txns[i].categoryId),
              showCustomer: false,
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TransactionEditPage(existing: txns[i]),
                ),
              ),
            ),
          ),
          if (i != count - 1) divider,
        ],
        if (count < txns.length) ...[
          divider,
          TextButton(
            key: const ValueKey('customer_txns_show_more'),
            style: TextButton.styleFrom(
              minimumSize: const Size(48, Taps.minHeight),
            ),
            onPressed: () =>
                setState(() => _shown += _CustomerTxnHistory.pageSize),
            child: Text(
              'Show more ({count})'.trArgs({
                'count': Fmt.number(txns.length - count),
              }),
            ),
          ),
        ],
      ],
    );
  }
}
