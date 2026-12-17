import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../core/record_sales.dart';
import '../core/record_sales_controller.dart';
import '../data/models.dart';
import '../data/repository.dart';
import 'design.dart';
import 'forms/contact_edit_page.dart';
import 'forms/sell_subscription_page.dart';
import 'widgets/widgets.dart';

/// Confirmation queue for `poolland://record-sales` links.
///
/// Every event is shown with what it matched — customer, plan,
/// volume, duration, expiry — and nothing is recorded from here
/// directly: the record button opens the ordinary sale form
/// prefilled, where amount and payment (cash / credit / partial)
/// are chosen and saved exactly like a manual sale. Dismissing an
/// event, cancelling the form, or closing the queue records nothing
/// and consumes nothing; the same link can be opened again.
class RecordSalesQueuePage extends StatefulWidget {
  const RecordSalesQueuePage({super.key, required this.controller});

  final RecordSalesController controller;

  @override
  State<RecordSalesQueuePage> createState() => _RecordSalesQueuePageState();
}

class _RecordSalesQueuePageState extends State<RecordSalesQueuePage> {
  /// Event whose customer/form page is currently open; guards the
  /// double-tap that would open the same event twice.
  String? _busyEventId;
  bool _closing = false;
  Route<void>? _route;

  RecordSalesController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_maybeAutoClose);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of<void>(context);
  }

  @override
  void dispose() {
    _controller.removeListener(_maybeAutoClose);
    super.dispose();
  }

  /// The queue closes itself when the last event is recorded or
  /// dismissed. When that happens under an open sale form, the
  /// queue route removes itself from beneath the form, so saving
  /// the last sale lands straight back home instead of flashing
  /// the empty queue on the way.
  void _maybeAutoClose() {
    if (_closing || _controller.hasPending) return;
    _closing = true;
    final route = _route;
    if (_busyEventId != null &&
        route != null &&
        route.isActive &&
        !route.isCurrent) {
      Navigator.of(context).removeRoute(route);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _confirmCancel() async {
    final ok = await confirmDialog(
      context,
      title: 'Close the queue?',
      message:
          'Unrecorded items will be removed from the queue. Nothing '
                  'is recorded, and opening the same link again brings '
                  'them back.'
              .tr,
      okLabel: 'Close queue',
    );
    if (!ok || !mounted) return;
    _closing = true;
    _controller.clearPending();
    Navigator.of(context).pop();
  }

  void _dismiss(RecordSaleEvent event, int index) {
    // Resolved before dismissing: dismissing the last event closes
    // the queue, and the Undo has to outlive the page.
    final messenger = ScaffoldMessenger.of(context);
    _controller.dismiss(event);
    showMessengerSnack(
      messenger,
      'Removed from the queue. It was not recorded.',
      actionLabel: 'Undo',
      onAction: () => _controller.restoreDismissed(event, index),
    );
  }

  Future<void> _record(RecordSaleEvent event) async {
    if (_busyEventId != null) return;
    setState(() => _busyEventId = event.eventId);
    try {
      final repo = context.read<AppRepository>();
      // Matching is resolved at tap time, not when the link arrived:
      // an earlier event in this batch may have just created the
      // customer (or the user may have added a plan since).
      final customerMatch = matchRecordSaleCustomer(event, repo.customers);
      Customer? customer = customerMatch.customer;
      switch (customerMatch.kind) {
        case RecordSaleCustomerMatchKind.unique:
          break;
        case RecordSaleCustomerMatchKind.ambiguous:
          // Opens with no customer selected; the banner says why.
          customer = null;
        case RecordSaleCustomerMatchKind.missing:
          // Creating the customer is this explicit tap plus the
          // contact form's own save — never a side effect of the
          // link arriving.
          customer = await Navigator.push<Customer>(
            context,
            MaterialPageRoute(
              builder: (_) => ContactEditPage(initialName: event.username),
            ),
          );
          if (customer == null || !mounted) return;
        case RecordSaleCustomerMatchKind.archivedOnly:
          if (customer == null) {
            // Several archived matches: let the user pick in the form
            // (or create), rather than restoring a guessed one.
            break;
          }
          // The button said "Restore customer and record"; this tap
          // is the explicit un-archive.
          await repo.updateCustomer(customer.copyWith(archived: false));
          if (!mounted) return;
          customer = repo.customerById(customer.id) ?? customer;
      }
      final today = J.today;
      final planMatch = matchRecordSalePlan(
        event,
        repo.activePlans,
        today: today,
      );
      final prefill = RecordSalePrefill(
        event: event,
        customer: customer,
        plan: planMatch.plan,
        customerAmbiguous:
            customerMatch.kind == RecordSaleCustomerMatchKind.ambiguous ||
            (customerMatch.kind == RecordSaleCustomerMatchKind.archivedOnly &&
                customer == null),
        start: today,
        end: event.endDateFor(today),
        onSaved: (_) => _controller.markConsumed(event),
        onUndo: (_) => _controller.requeueAfterUndo(event),
      );
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SellSubscriptionPage(recordSale: prefill),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busyEventId = null);
        _maybeAutoClose();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final pending = _controller.pending;
        return PopScope(
          // Back/close with items waiting is a cancel, and a cancel
          // is confirmed: it discards the queue (recording and
          // consuming nothing), which an accidental swipe should
          // not do silently.
          canPop: pending.isEmpty,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _confirmCancel();
          },
          child: Scaffold(
            appBar: AppBar(
              title: Text('Record sales'.tr),
              actions: [
                if (pending.isNotEmpty)
                  IconButton(
                    key: const ValueKey('record_sales_close'),
                    tooltip: 'Close'.tr,
                    onPressed: _confirmCancel,
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            body: pending.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          size: 42,
                          color: SemanticColors.of(context).revenue,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'All sales from the link are handled.'.tr,
                          style: const TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    children: [
                      Text(
                        '{count} sales from the link are waiting. '
                                'Nothing is recorded until you save '
                                'each one.'
                            .trArgs({'count': pending.length}),
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          height: 1.6,
                          color: SemanticColors.of(context).muted,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < pending.length; i++) ...[
                        _EventCard(
                          event: pending[i],
                          repo: repo,
                          busy: _busyEventId != null,
                          onRecord: () => _record(pending[i]),
                          onDismiss: () => _dismiss(pending[i], i),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _EventCard extends StatelessWidget {
  const _EventCard({
    required this.event,
    required this.repo,
    required this.busy,
    required this.onRecord,
    required this.onDismiss,
  });

  final RecordSaleEvent event;
  final AppRepository repo;
  final bool busy;
  final VoidCallback onRecord;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final today = J.today;
    final customerMatch = matchRecordSaleCustomer(event, repo.customers);
    final planMatch = matchRecordSalePlan(
      event,
      repo.activePlans,
      today: today,
    );
    final isRenewal = event.kind == RecordSaleKind.renewal;
    final expiry = event.expiryDate;
    final facts = <String>[
      if (event.templateName.isNotEmpty) event.templateName,
      event.volumeGb == null
          ? 'Unlimited volume'.tr
          : '{volume} GB'.trArgs({
              'volume': Fmt.number(
                event.volumeGb!,
                decimals: event.volumeGb == event.volumeGb!.roundToDouble()
                    ? 0
                    : 2,
              ),
            }),
      if (event.durationDays != null)
        '{days} days'.trArgs({'days': event.durationDays}),
      if (expiry != null) 'Ends on {date}'.trArgs({'date': J.d(expiry)}),
    ];
    final (
      customerLine,
      customerIcon,
      customerOk,
    ) = switch (customerMatch.kind) {
      RecordSaleCustomerMatchKind.unique => (
        'Customer: {name}'.trArgs({'name': customerMatch.customer!.name}),
        Icons.person_outline_rounded,
        true,
      ),
      RecordSaleCustomerMatchKind.ambiguous => (
        'More than one customer matches this username'.tr,
        Icons.people_outline_rounded,
        false,
      ),
      RecordSaleCustomerMatchKind.missing => (
        'No customer with this username yet'.tr,
        Icons.person_add_alt_1_rounded,
        false,
      ),
      RecordSaleCustomerMatchKind.archivedOnly => (
        customerMatch.customer != null
            ? 'Customer {name} is archived'.trArgs({
                'name': customerMatch.customer!.name,
              })
            : 'Matching customers are archived'.tr,
        Icons.archive_outlined,
        false,
      ),
    };
    final plan = planMatch.plan;
    final (planLine, planOk) = plan != null
        ? (
            'Plan: {name} • {price}'.trArgs({
              'name': plan.name,
              'price': Money.text(plan.price, currency: plan.currency),
            }),
            true,
          )
        : (
            planMatch.candidateCount > 1
                ? 'Several plans match; select one in the form'.tr
                : 'No matching plan; select one in the form'.tr,
            false,
          );
    final recordLabel = switch (customerMatch.kind) {
      RecordSaleCustomerMatchKind.missing => 'Create customer and record',
      RecordSaleCustomerMatchKind.archivedOnly
          when customerMatch.customer != null =>
        'Restore customer and record',
      _ => isRenewal ? 'Record renewal' : 'Record sale',
    };

    return CardBox(
      key: ValueKey('record_sale_${event.eventId}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppChip(
                label: Text((isRenewal ? 'Renewal' : 'Purchase').tr),
                icon: isRenewal
                    ? Icons.autorenew_rounded
                    : Icons.shopping_bag_outlined,
                tinted: true,
                accent: isRenewal
                    ? SemanticColors.of(context).info
                    : SemanticColors.of(context).revenue,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  event.username,
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: FontSizes.title,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                key: ValueKey('record_sale_dismiss_${event.eventId}'),
                tooltip: 'Skip this one'.tr,
                onPressed: busy ? null : onDismiss,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            facts.join(' • '),
            style: TextStyle(
              fontSize: FontSizes.caption,
              height: 1.6,
              color: SemanticColors.of(context).muted,
            ),
          ),
          const SizedBox(height: 6),
          _StatusLine(icon: customerIcon, text: customerLine, ok: customerOk),
          const SizedBox(height: 2),
          _StatusLine(
            icon: Icons.local_offer_outlined,
            text: planLine,
            ok: planOk,
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: ValueKey('record_sale_record_${event.eventId}'),
            onPressed: busy ? null : onRecord,
            icon: Icon(
              isRenewal ? Icons.autorenew_rounded : Icons.check_rounded,
              size: 18,
            ),
            label: Text(recordLabel.tr),
          ),
        ],
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.icon, required this.text, required this.ok});

  final IconData icon;
  final String text;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    final color = ok
        ? SemanticColors.of(context).revenue
        : SemanticColors.of(context).warning;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: FontSizes.caption, height: 1.6),
          ),
        ),
      ],
    );
  }
}
