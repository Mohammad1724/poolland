import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/debounce.dart';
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
import 'motion_kit.dart';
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
      if (customerMatch.kind != RecordSaleCustomerMatchKind.unique) {
        // Missing, ambiguous, or archived-only: the panel username
        // is not a poolland customer name yet, and forcing a new
        // customer for someone who already exists under another
        // name splits their ledger. The user chooses explicitly —
        // an existing customer (searchable), an archived match to
        // restore, or a brand-new customer — and nothing is
        // guessed or created before that choice.
        final choice = await showLedgerSheet<_CustomerChoice>(
          context,
          builder: (_) =>
              _ChooseCustomerSheet(event: event, match: customerMatch),
        );
        if (choice == null || !mounted) return;
        if (choice.createNew) {
          // Creating the customer is this explicit choice plus the
          // contact form's own save — never a side effect of the
          // link arriving. The username is prefilled as both name
          // and Telegram handle, visible and editable in the form,
          // so the next link for this panel user matches at once.
          customer = await Navigator.push<Customer>(
            context,
            MaterialPageRoute(
              builder: (_) => ContactEditPage(
                initialName: event.username,
                initialTelegram: event.username,
              ),
            ),
          );
          if (customer == null || !mounted) return;
        } else {
          customer = await _applyCustomerChoice(repo, event, choice);
          if (customer == null || !mounted) return;
        }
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
        // Ambiguity is resolved in the chooser before the form
        // opens, so the form always starts with the chosen
        // customer and no warning banner about it.
        customerAmbiguous: false,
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

  /// Apply an explicit existing-customer choice from the chooser.
  ///
  /// Picking an archived customer is the explicit un-archive.
  /// Remembering the mapping — storing the panel username in the
  /// customer's Telegram field so the next link matches them —
  /// happens only when the user ticked it in the chooser, and
  /// never silently over a different handle already there: that
  /// overwrite is confirmed with both values shown, and declining
  /// it still records for the chosen customer, just unremembered.
  Future<Customer?> _applyCustomerChoice(
    AppRepository repo,
    RecordSaleEvent event,
    _CustomerChoice choice,
  ) async {
    var customer = choice.customer!;
    var telegram = customer.telegram;
    if (choice.rememberMapping &&
        normalizeRecordSaleUsername(telegram) !=
            normalizeRecordSaleUsername(event.username)) {
      if (telegram.trim().isNotEmpty) {
        final overwrite = await confirmDialog(
          context,
          title: 'Replace the Telegram handle?',
          message:
              '{name} already has {old} in the Telegram field. '
                      'Replace it with the panel username {username} '
                      'so the next link matches them?'
                  .trArgs({
                    'name': customer.name,
                    'old': telegram.trim(),
                    'username': event.username,
                  }),
          okLabel: 'Replace',
        );
        if (!mounted) return null;
        if (overwrite) telegram = event.username;
      } else {
        telegram = event.username;
      }
    }
    if (customer.archived || telegram != customer.telegram) {
      await repo.updateCustomer(
        customer.copyWith(archived: false, telegram: telegram),
      );
      if (!mounted) return null;
      customer = repo.customerById(customer.id) ?? customer;
    }
    return customer;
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
      // Not a forced new customer: the tap opens the chooser —
      // existing customer, archived match, or create new.
      RecordSaleCustomerMatchKind.missing ||
      RecordSaleCustomerMatchKind.ambiguous ||
      RecordSaleCustomerMatchKind.archivedOnly => 'Choose customer and record',
      RecordSaleCustomerMatchKind.unique =>
        isRenewal ? 'Record renewal' : 'Record sale',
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

/// What the user picked in [_ChooseCustomerSheet]: an existing
/// customer (with whether to remember the panel-username mapping
/// on them), or creating a new one.
class _CustomerChoice {
  const _CustomerChoice.existing(this.customer, {required this.rememberMapping})
    : createNew = false;

  const _CustomerChoice.createNew()
    : customer = null,
      rememberMapping = false,
      createNew = true;

  final Customer? customer;
  final bool rememberMapping;
  final bool createNew;
}

/// Explicit customer choice for an event whose panel username does
/// not uniquely match an active customer.
///
/// The matches behind an ambiguous/archived result are pinned at
/// the top (archived ones labelled — picking one restores them),
/// every active customer is searchable below, and creating a new
/// customer stays one tap away. The remember checkbox is off by
/// default: storing the panel username on the chosen customer is
/// the user's explicit opt-in, never a side effect of recording.
class _ChooseCustomerSheet extends StatefulWidget {
  const _ChooseCustomerSheet({required this.event, required this.match});

  final RecordSaleEvent event;
  final RecordSaleCustomerMatch match;

  @override
  State<_ChooseCustomerSheet> createState() => _ChooseCustomerSheetState();
}

class _ChooseCustomerSheetState extends State<_ChooseCustomerSheet> {
  final TextEditingController _search = TextEditingController();
  final _searchDebouncer = Debouncer();
  bool _remember = false;

  /// The search text the list is filtered by: follows the field after
  /// the user pauses, like the other search pages, instead of
  /// re-filtering every customer on each keystroke.
  String _query = '';

  /// Normalised name, Telegram handle and phone per active customer,
  /// rebuilt only when the repository replaces its customer list.
  List<Customer>? _indexSource;
  Map<String, (String, String, String)> _index = const {};

  @override
  void dispose() {
    _searchDebouncer.dispose();
    _search.dispose();
    super.dispose();
  }

  static (String, String, String) _computeKeys(Customer c) => (
    normalizeRecordSaleUsername(c.name),
    normalizeRecordSaleUsername(c.telegram),
    Fmt.normalizeDigits(c.phone),
  );

  /// Pinned matches can include archived customers, which are not in
  /// the index; those few are normalised on the fly.
  (String, String, String) _keysOf(Customer c) =>
      _index[c.id] ?? _computeKeys(c);

  void _syncIndex(List<Customer> customers) {
    if (identical(customers, _indexSource)) return;
    _indexSource = customers;
    _index = {for (final c in customers) c.id: _computeKeys(c)};
  }

  String get _subtitle => switch (widget.match.kind) {
    RecordSaleCustomerMatchKind.missing =>
      'No customer matches {username} yet. Choose an existing '
              'customer, or create a new one.'
          .trArgs({'username': widget.event.username}),
    RecordSaleCustomerMatchKind.ambiguous =>
      'More than one customer matches {username}. Choose the '
              'right one.'
          .trArgs({'username': widget.event.username}),
    RecordSaleCustomerMatchKind.archivedOnly =>
      'Only archived customers match {username}. Choose one to '
              'restore, another customer, or create a new one.'
          .trArgs({'username': widget.event.username}),
    RecordSaleCustomerMatchKind.unique => '',
  };

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final accent = SemanticColors.of(context).primary;
    _syncIndex(repo.activeCustomers);
    final query = normalizeRecordSaleUsername(_query);
    final phoneQuery = Fmt.normalizeDigits(_query.trim());
    bool visible(Customer c) {
      if (query.isEmpty) return true;
      final (name, telegram, phone) = _keysOf(c);
      return name.contains(query) ||
          telegram.contains(query) ||
          phone.contains(phoneQuery);
    }

    final pinned = widget.match.matches.where(visible).toList();
    final pinnedIds = pinned.map((c) => c.id).toSet();
    final others = repo.activeCustomers
        .where((c) => !pinnedIds.contains(c.id) && visible(c))
        .toList();
    // Row 0 is «create new», then pinned and other customers; an empty
    // result adds the «no customers» line.
    final customerRows = [...pinned, ...others];
    final showEmpty = customerRows.isEmpty;
    final rowCount = 1 + customerRows.length + (showEmpty ? 1 : 0);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(Radii.sheet),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SheetHandle(),
          const SizedBox(height: 10),
          Text(
            'Choose customer'.tr,
            style: const TextStyle(
              fontSize: FontSizes.title,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _subtitle,
            style: TextStyle(
              fontSize: FontSizes.caption,
              height: 1.6,
              color: SemanticColors.of(context).muted,
            ),
          ),
          const SizedBox(height: 12),
          SearchField(
            controller: _search,
            hint: 'Customer name...'.tr,
            onChanged: (_) => _searchDebouncer.run(() {
              if (mounted) setState(() => _query = _search.text);
            }),
          ),
          const SizedBox(height: 10),
          Flexible(
            // Built lazily: only the rows on screen are created. A short
            // list still hugs its content; a long one fills the sheet.
            child: ListView.builder(
              shrinkWrap: rowCount <= 12,
              itemCount: rowCount,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return _ChoiceRow(
                  key: const ValueKey('record_sale_create_customer'),
                  icon: Icons.person_add_alt_1_rounded,
                  accent: accent,
                  title: 'Create new customer "{username}"'.trArgs({
                    'username': widget.event.username,
                  }),
                  onTap: () =>
                      Navigator.pop(context, const _CustomerChoice.createNew()),
                  );
                }
                final i = index - 1;
                if (i >= customerRows.length) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      'No customers yet'.tr,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: FontSizes.body,
                        color: SemanticColors.of(context).muted,
                      ),
                    ),
                  );
                }
                final customer = customerRows[i];
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: _CustomerRow(
                    customer: customer,
                    pinned: i < pinned.length,
                    onTap: () => Navigator.pop(
                      context,
                      _CustomerChoice.existing(
                        customer,
                        rememberMapping: _remember,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          InkWell(
            key: const ValueKey('record_sale_remember_mapping'),
            borderRadius: BorderRadius.circular(Radii.chip),
            onTap: () => setState(() => _remember = !_remember),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: _remember,
                  onChanged: (value) =>
                      setState(() => _remember = value ?? false),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Remember this match'.tr,
                          style: const TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'Save {username} in the chosen customer\'s '
                                  'Telegram field, so the next link can '
                                  'match them automatically.'
                              .trArgs({'username': widget.event.username}),
                          style: TextStyle(
                            fontSize: FontSizes.caption,
                            height: 1.6,
                            color: SemanticColors.of(context).muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CustomerRow extends StatelessWidget {
  const _CustomerRow({
    required this.customer,
    required this.pinned,
    required this.onTap,
  });

  final Customer customer;

  /// A match behind the ambiguous/archived result, pinned first.
  final bool pinned;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = SemanticColors.of(context).primary;
    final subtitle = customer.telegram.trim().isNotEmpty
        ? customer.telegram.trim()
        : customer.phone.trim();
    return InkWell(
      key: ValueKey('record_sale_choose_${customer.id}'),
      borderRadius: BorderRadius.circular(Radii.chip),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: pinned
              ? accent.withValues(alpha: 0.08)
              : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.03),
          borderRadius: BorderRadius.circular(Radii.chip),
          border: Border.all(
            color: pinned
                ? accent.withValues(alpha: 0.35)
                : Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: 0.10),
          ),
        ),
        child: Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: accent.withValues(alpha: 0.14),
              child: Text(
                customer.initial,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    customer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: FontSizes.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      textDirection: TextDirection.ltr,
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
            if (customer.archived) ...[
              const SizedBox(width: 8),
              AppChip(label: Text('Archived'.tr), tinted: true),
            ],
          ],
        ),
      ),
    );
  }
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.onTap,
  });

  final IconData icon;
  final Color accent;
  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(Radii.chip),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(Radii.chip),
          border: Border.all(color: accent.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 20, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
