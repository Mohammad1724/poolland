import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/format_utils.dart';
import '../../core/haptics.dart';
import '../../core/jalali_utils.dart';
import '../../core/money.dart';
import '../../core/record_sales.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../data/store.dart';
import '../design.dart';
import '../widgets/widgets.dart';
import '../motion_kit.dart';
import 'contact_edit_page.dart';
import 'plan_edit_page.dart';
import 'sms_review_sheet.dart';

import '../../core/localization.dart';
import 'form_guards.dart';

/// Record a new subscription sale, renewal, or edit an existing subscription
class SellSubscriptionPage extends StatefulWidget {
  const SellSubscriptionPage({
    super.key,
    this.contact,
    this.plan,
    this.renewFrom,
    this.existing,
    this.recordSale,
  });

  final Customer? contact;
  final Plan? plan;
  final Subscription? renewFrom;
  final Subscription? existing;

  /// Prefill from a `poolland://record-sales` queue event. The form
  /// is the same manual sale/renewal form — same fields, same save
  /// path, same Undo — with the panel's facts filled in for the user
  /// to check. Mutually exclusive with [renewFrom]/[existing].
  final RecordSalePrefill? recordSale;

  @override
  State<SellSubscriptionPage> createState() => _SellSubscriptionPageState();
}

class _SellSubscriptionPageState extends State<SellSubscriptionPage>
    with UnsavedChangesGuard {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _price = TextEditingController();
  final _received = TextEditingController();
  final _dataLimit = TextEditingController();
  final _usedVolume = TextEditingController();
  final _note = TextEditingController();

  Customer? _contact;
  Plan? _plan;
  String _currency = 'IRT';
  String _receiveCurrency = 'IRT';
  DateTime _start = DateTime.now();
  DateTime _end = DateTime.now();
  int _durationValue = 1;
  bool _unitIsMonth = true;
  bool _manualEnd = false;
  bool _autoRenew = false;
  bool _resetPrevious = false;
  String? _categoryId;
  bool _saving = false;
  bool _detailsExpanded = false;

  /// One operation id per form instance: a double-tap or a retry after
  /// a failed write reuses it, so the repository records one sale.
  /// A record-sales event instead derives it from the event id, so
  /// cancelling and re-opening the same event — or re-opening the
  /// link after the consumed-id cap forgot it — still lands on the
  /// original sale rather than recording a second one.
  late final String _operationId;

  bool get isRenew => widget.renewFrom != null;
  bool get isEdit => widget.existing != null;

  /// Renewal wording also for a link event of kind renewal, which
  /// has no previous subscription in the ledger to renew from.
  bool get _isRenewal =>
      isRenew ||
      widget.recordSale?.event.kind == RecordSaleKind.renewal;

  static String _volumeText(double? value) => value == null
      ? ''
      : groupedNumber(
          value,
          decimals: value == value.roundToDouble() ? 0 : 2,
        );

  void _prefillVolume({double? limit, double? used}) {
    _dataLimit.text = _volumeText(limit);
    _usedVolume.text = _volumeText(used);
  }

  @override
  void initState() {
    super.initState();
    _operationId = widget.recordSale == null
        ? LocalStore.newId()
        : 'record-sales:${widget.recordSale!.event.eventId}';
    final repo = context.read<AppRepository>();
    _currency = repo.settings.baseCurrency;
    _receiveCurrency = repo.settings.baseCurrency;
    _categoryId = repo.defaultCategoryId(
      TxnKind.income,
      scope: TxnScope.business,
    );
    // Default service name in the UI language («اشتراک», never the
    // English key leaking into a Persian form). Cursor at the end so
    // the first keystroke does not insert before the existing text.
    final defaultTitle = 'Subscription'.tr;
    _title.value = TextEditingValue(
      text: defaultTitle,
      selection: TextSelection.collapsed(offset: defaultTitle.length),
    );
    _plan = widget.plan;

    final editSub = widget.existing;
    final old = widget.renewFrom;
    if (editSub != null) {
      _contact = repo.customerById(editSub.customerId);
      _plan = repo.planById(editSub.planId);
      _title.text = editSub.planName;
      _price.text = groupedNumber(
        editSub.amount,
        decimals: Money.decimals(editSub.currency),
      );
      _currency = editSub.currency;
      _receiveCurrency = editSub.currency;
      _start = editSub.startDate;
      _end = editSub.endDate;
      _manualEnd = true;
      _autoRenew = editSub.autoRenew;
      _note.text = editSub.note;
      // A limit mentioned only in the name is a prefill for the user to
      // confirm, not silently saved data.
      _prefillVolume(
        limit:
            editSub.dataLimitGb ??
            _plan?.dataLimitGb ??
            planVolumeGbFromName(editSub.planName),
        used: editSub.usedGb,
      );
      final days = editSub.durationDays;
      _durationValue = days > 25
          ? (days / 30).round().clamp(1, 60)
          : days.clamp(1, 365);
      _unitIsMonth = days > 25;
    } else if (old != null) {
      _contact = repo.customerById(old.customerId);
      _plan = repo.planById(old.planId);
      _title.text = old.planName;
      _price.text = groupedNumber(
        old.amount,
        decimals: Money.decimals(old.currency),
      );
      _currency = old.currency;
      _receiveCurrency = old.currency;
      final nextDay = J.addDays(old.endDate, 1);
      final today = J.today;
      _start = nextDay.isBefore(today) ? today : nextDay;
      _autoRenew = old.autoRenew;
      _note.text = old.note;
      // Renewal carries the total volume over and starts used volume
      // blank for the new period.
      _prefillVolume(
        limit:
            old.dataLimitGb ??
            _plan?.dataLimitGb ??
            planVolumeGbFromName(old.planName),
      );
      final plan = _plan;
      if (plan != null) {
        _durationValue = plan.durationValue;
        _unitIsMonth = plan.durationUnit == PlanDurationUnit.month;
      } else {
        final days = old.durationDays;
        _durationValue = days > 25 ? (days / 30).round().clamp(1, 60) : days;
        _unitIsMonth = days > 25;
      }
      final price = old.amount;
      _received.text = groupedNumber(
        price,
        decimals: Money.decimals(_receiveCurrency),
      );
    } else if (widget.recordSale != null) {
      // Link prefill: panel facts (username's customer, template,
      // volume, expiry) filled in, money from the matched plan.
      // Payment defaults to credit (نسیه): a cash payment arrives
      // as a bank SMS to record separately, so assuming cash here
      // would double-count it. Tapping Cash still switches.
      final prefill = widget.recordSale!;
      final event = prefill.event;
      _contact = prefill.customer;
      _plan = prefill.plan;
      _start = prefill.start;
      _end = prefill.end;
      // The end is the panel's expiry (or its duration from today);
      // moving the start date must not silently shift it.
      _manualEnd = true;
      final days =
          event.effectiveDurationDays(prefill.start) ??
          prefill.end.difference(J.dateOnly(prefill.start)).inDays + 1;
      _durationValue = days.clamp(1, 1825);
      _unitIsMonth = false;
      final plan = _plan;
      if (plan != null) {
        _title.text = plan.name;
        _price.text = groupedNumber(
          plan.price,
          decimals: Money.decimals(plan.currency),
        );
        _currency = plan.currency;
        _receiveCurrency = plan.currency;
        _received.text = '0';
      } else {
        _received.text = '0';
        if (event.templateName.isNotEmpty) {
          _title.text = event.templateName;
        }
      }
      // The panel's volume is the fact; the plan's is only a fallback
      // for a template that did not state one.
      _prefillVolume(
        limit:
            event.volumeGb ??
            plan?.dataLimitGb ??
            (plan == null ? null : planVolumeGbFromName(plan.name)),
      );
      // Anything the user still has to decide or fix starts visible,
      // never hidden behind More details.
      _detailsExpanded =
          _contact == null ||
          plan == null ||
          prefill.end.isBefore(J.dateOnly(prefill.start));
    } else {
      _contact = widget.contact;
      final plan = _plan;
      if (plan != null) {
        _title.text = plan.name;
        _price.text = groupedNumber(
          plan.price,
          decimals: Money.decimals(plan.currency),
        );
        _currency = plan.currency;
        _receiveCurrency = plan.currency;
        _durationValue = plan.durationValue;
        _unitIsMonth = plan.durationUnit == PlanDurationUnit.month;
        _received.text = groupedNumber(
          plan.price,
          decimals: Money.decimals(_receiveCurrency),
        );
        _prefillVolume(
          limit: plan.dataLimitGb ?? planVolumeGbFromName(plan.name),
        );
      }
    }
    if (widget.recordSale == null) {
      _end = editSub?.endDate ?? _computeEnd();
    }
    markFormPristine();
    watchFormFields([_title, _price, _received, _dataLimit, _usedVolume, _note]);
  }

  @override
  List<Object?> formSnapshot() => [
    _title.text.trim(),
    _price.text.trim(),
    _received.text.trim(),
    _dataLimit.text.trim(),
    _usedVolume.text.trim(),
    _note.text.trim(),
    _contact?.id,
    _plan?.id,
    _currency,
    _receiveCurrency,
    _start,
    _end,
    _durationValue,
    _unitIsMonth,
    _manualEnd,
    _autoRenew,
    _resetPrevious,
    _categoryId,
  ];

  @override
  void dispose() {
    _title.dispose();
    _price.dispose();
    _received.dispose();
    _dataLimit.dispose();
    _usedVolume.dispose();
    _note.dispose();
    super.dispose();
  }

  DateTime _computeEnd() {
    final base = J.dateOnly(_start);
    if (_unitIsMonth) {
      return J.addDays(J.addMonths(base, _durationValue), -1);
    }
    return DateTime(
      base.year,
      base.month,
      base.day,
    ).add(Duration(days: _durationValue - 1));
  }

  /// «ریست اشتراک قبلی»: refresh the previous subscription in
  /// place instead of stacking a new period after it. Switching on
  /// restarts the period today with the form duration and zeroes
  /// used volume; dates stay editable in More details. Switching
  /// off restores the ordinary renewal start (day after old expiry).
  void _setResetPrevious(bool value) {
    final old = widget.renewFrom;
    if (old == null) return;
    setState(() {
      _resetPrevious = value;
      if (value) {
        _start = J.today;
        _manualEnd = false;
        _end = _computeEnd();
        _usedVolume.text = groupedNumber(0);
      } else {
        final nextDay = J.addDays(old.endDate, 1);
        final today = J.today;
        _start = nextDay.isBefore(today) ? today : nextDay;
        _manualEnd = false;
        _end = _computeEnd();
        _usedVolume.text = '';
      }
    });
  }

  void _applyPlan(Plan? plan) {
    setState(() {
      _plan = plan;
      if (plan != null) {
        _title.text = plan.name;
        _price.text = groupedNumber(
          plan.price,
          decimals: Money.decimals(plan.currency),
        );
        _currency = plan.currency;
        _receiveCurrency = plan.currency;
        _durationValue = plan.durationValue;
        _unitIsMonth = plan.durationUnit == PlanDurationUnit.month;
        // A link event's panel expiry outranks the plan's duration:
        // choosing a plan to get its price must not move the end
        // date the panel already set. Without an expiry, the plan
        // duration is exactly what should set the end.
        if (widget.recordSale?.fixedEnd != true) {
          _manualEnd = false;
          _end = _computeEnd();
        }
        // Auto-record defaults to credit; picking a plan for its
        // price must not flip it to cash. Only a received amount
        // the user already entered (cash/partial) carries over.
        if (widget.recordSale == null) {
          _received.text = groupedNumber(
            plan.price,
            decimals: Money.decimals(_receiveCurrency),
          );
        } else if (parseAmount(_received.text) <= 0) {
          _received.text = '0';
        }
        // Likewise the panel's stated volume outranks the plan's.
        final eventVolume = widget.recordSale?.event.volumeGb;
        _dataLimit.text = _volumeText(
          eventVolume ??
              plan.dataLimitGb ??
              planVolumeGbFromName(plan.name),
        );
      }
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _saveOnce();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveOnce() async {
    final repo = context.read<AppRepository>();
    if (_contact == null) {
      showSnack(context, 'Select a customer first.', error: true);
      return;
    }
    if (_formKey.currentState?.validate() != true) {
      // A hidden detail can be the invalid field; open the section so
      // its error is visible instead of failing silently.
      if (!_detailsExpanded && mounted) {
        setState(() => _detailsExpanded = true);
      }
      return;
    }
    if (J.dateOnly(_end).isBefore(J.dateOnly(_start))) {
      // A subscription cannot end before it starts. Reachable from a
      // link whose panel expiry is already past; the dates are in
      // More details, so open it and let the user fix them.
      if (!_detailsExpanded && mounted) {
        setState(() => _detailsExpanded = true);
      }
      showSnack(
        context,
        'The end date is before the start date.',
        error: true,
      );
      return;
    }
    // Resolved before the write: the page pops itself right after it, and
    // the confirmation has to outlive the page.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final price = parseAmount(_price.text);
    final received = parseAmount(_received.text);
    // Receiving more than the price (same currency) used to be saved
    // without a word; the extra becomes customer credit, so confirm it.
    if (!isEdit && _currency == _receiveCurrency && received > price) {
      final ok = await confirmOverpayment(
        context,
        extra: received - price,
        currency: _currency,
      );
      if (!ok || !mounted) return;
    }
    final dataLimit = _dataLimit.text.trim().isEmpty
        ? null
        : tryParseDecimalQuantity(_dataLimit.text);
    final usedVolume = _usedVolume.text.trim().isEmpty
        ? null
        : tryParseDecimalQuantity(_usedVolume.text);
    final titleText = _title.text.trim().isEmpty
        ? 'Subscription'.tr
        : _title.text.trim();
    if (isEdit) {
      final editSub = widget.existing!;
      await repo.saveSubscription(
        Subscription(
          id: editSub.id,
          customerId: _contact!.id,
          planId: _plan?.id,
          planName: titleText,
          startDate: J.dateOnly(_start),
          endDate: J.dateOnly(_end),
          amount: price,
          currency: _currency,
          deviceCount: editSub.deviceCount,
          note: _note.text.trim(),
          autoRenew: _autoRenew,
          createdAt: editSub.createdAt,
          dataLimitGb: dataLimit,
          usedGb: usedVolume,
          volumeUpdatedAt: usedVolume == null
              ? null
              : (usedVolume != editSub.usedGb ||
                        dataLimit != editSub.dataLimitGb)
              ? DateTime.now()
              : editSub.volumeUpdatedAt,
        ),
      );
      if (!mounted) return;
      showMessengerSnack(messenger, 'Subscription updated');
      navigator.pop();
      return;
    }
    final resetOld =
        (_resetPrevious &&
            isRenew &&
            _contact!.id == widget.renewFrom!.customerId)
        ? widget.renewFrom
        : null;
    final resetResult = resetOld == null
        ? null
        : await repo.resetRenewSubscription(
            previous: resetOld,
            plan: _plan,
            title: titleText,
            price: price,
            currencyCode: _currency,
            start: _start,
            end: _end,
            saleDate: J.today,
            received: received,
            receiveCurrency: _receiveCurrency,
            autoRenew: _autoRenew,
            note: _note.text.trim(),
            categoryId: _categoryId,
            dataLimitGb: dataLimit,
            operationId: _operationId,
          );
    final sold =
        resetResult?.subscription ??
        await repo.sellSubscription(
          customer: _contact!,
          plan: _plan,
          title: titleText,
          price: price,
          currencyCode: _currency,
          start: _start,
          end: _end,
          // Money is recorded today even when the renewed period only
          // starts after the old expiry.
          saleDate: J.today,
          received: received,
          receiveCurrency: _receiveCurrency,
          autoRenew: _autoRenew,
          note: _note.text.trim(),
          categoryId: _categoryId,
          // Explicit values (null included): clearing the field must not
          // silently re-inherit the plan/old limit in the repository.
          dataLimitGb: dataLimit,
          usedGb: usedVolume,
          operationId: _operationId,
        );
    // A link event is consumed only now, after its sale is saved.
    // If marking it fails, stay in the form: saving again reuses the
    // deterministic operation id and lands on this same sale, so the
    // retry can finish the marking without recording anything twice.
    final prefill = widget.recordSale;
    if (prefill != null) {
      try {
        await prefill.onSaved(sold);
      } catch (_) {
        if (!mounted) return;
        showMessengerSnack(
          messenger,
          'The sale is recorded, but the link event could not be '
              'marked as done. Save again to retry.',
          error: true,
        );
        return;
      }
    }
    if (!mounted) return;
    MoneyCelebration.recorded(context);
    showMessengerSnack(
      messenger,
      _isRenewal ? 'Subscription renewed' : 'Sale recorded',
      actionLabel: 'Undo',
      onAction: () async {
        try {
          if (resetResult != null) {
            await repo.undoResetRenewal(resetResult);
          } else {
            await repo.undoSale(sold.id);
          }
          // Undoing a link sale also un-consumes its event and puts
          // it back in the queue, ready to record again.
          await prefill?.onUndo(sold);
        } catch (_) {
          showMessengerSnack(
            messenger,
            'Undo failed. The sale is still recorded.',
            error: true,
          );
        }
      },
    );
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final currencies = repo.settings.currencies;

    return guardUnsavedChanges(child: Scaffold(
      appBar: AppBar(
        title: Text(
          (isEdit
                  ? 'Edit subscription'
                  : _isRenewal
                  ? 'Renew subscription'
                  : 'Sell a subscription')
              .tr,
        ),
      ),
      bottomNavigationBar: FormActionBar(
        label: isEdit
            ? 'Save changes'
            : _isRenewal
            ? 'Record renewal'
            : 'Record sale',
        icon: isEdit
            ? Icons.save_outlined
            : _isRenewal
            ? Icons.autorenew_rounded
            : Icons.check_rounded,
        // A sale without a customer has nowhere to go: the account cannot be
        // updated and the subscription has no owner. Say so before the tap
        // instead of only after it.
        hint: _contact == null ? 'Select a customer first.'.tr : null,
        // Visually disabled (greyed) until a customer is chosen, not
        // a full-strength button that only complains after the tap.
        onPressed: _contact == null ? null : _save,
      ),
      body: Form(
        key: _formKey,
        child: FormPageContent(
          maxWidth: 760,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              if (widget.recordSale != null) ...[
                _RecordSaleBanner(prefill: widget.recordSale!),
                const SizedBox(height: 14),
              ],
              // ---------- Customer ----------
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _price,
                      builder: (context, _, _) => ContactSelectorSection(
                        repo: repo,
                        selectedCustomer: _contact,
                        referenceAmount: parseAmount(_price.text),
                        isDeposit: true,
                        placeholder: 'Select customer',
                        onSelectCustomer: (c) => setState(() => _contact = c),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'New customer'.tr,
                    onPressed: () async {
                      final created = await Navigator.push<Customer>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ContactEditPage(
                            // From a link, the panel username is the
                            // obvious customer name; still the user's
                            // explicit save that creates the customer.
                            initialName:
                                widget.recordSale?.event.username,
                            initialTelegram:
                                widget.recordSale?.event.username,
                          ),
                        ),
                      );
                      if (created != null && mounted) {
                        setState(() => _contact = created);
                      }
                    },
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // ---------- Saved plan ----------
              SelectField<Plan>(
                label: 'Plan'.tr,
                icon: Icons.local_offer_outlined,
                value: _plan,
                items: repo.activePlans,
                clearable: true,
                labelOf: (p) => p.name,
                subOf: (p) =>
                    '${Money.text(p.price, currency: p.currency)} • ${p.durationLabel}',
                extraActionLabel: 'Manage plans',
                onExtraAction: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const PlansPage()),
                ),
                onChanged: _applyPlan,
              ),
              const SizedBox(height: 14),

              AmountField(
                controller: _price,
                label: 'Sale amount'.tr,
                currency: _currency,
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 14),

              CardBox(
                key: const ValueKey('sale_date_summary'),
                onTap: () => setState(() => _detailsExpanded = true),
                child: Row(
                      children: [
                        const Icon(Icons.calendar_month_outlined, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${J.dShort(_start)} – ${J.dShort(_end)}',
                            style: const TextStyle(
                              fontSize: FontSizes.body,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          '{days} days'.trArgs({
                            'days': Fmt.number(
                              _end.difference(J.dateOnly(_start)).inDays + 1,
                            ),
                          }),
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            fontWeight: FontWeight.w700,
                            color: SemanticColors.of(context).revenue,
                          ),
                        ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              if (isRenew &&
                  _contact?.id == widget.renewFrom!.customerId) ...[
                CardBox(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: Taps.minHeight,
                    ),
                    child: SwitchListTile(
                      key: const ValueKey('reset_previous_switch'),
                      contentPadding: EdgeInsets.zero,
                      value: _resetPrevious,
                      onChanged: _setResetPrevious,
                      title: Text(
                        'Reset previous subscription'.tr,
                        style: const TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        'Used volume goes to zero and its time restarts '
                                'today. No new subscription is created.'
                            .tr,
                        style: const TextStyle(fontSize: FontSizes.caption),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],

              if (!isEdit) ...[
                  ListenableBuilder(
                    listenable: Listenable.merge([_price, _received]),
                    builder: (context, _) {
                      final price = parseAmount(_price.text);
                      final received = parseAmount(_received.text);
                      final isCashFull =
                          price > 0 && (received - price).abs() < 1;
                      final isCredit = price > 0 && received <= 0;
                      final halfPrice = (price / 2).roundToDouble();
                      final isHalf =
                          price > 0 &&
                          halfPrice > 0 &&
                          (received - halfPrice).abs() < 1;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            _SalePayQuickChip(
                              chipKey: const ValueKey('sale_pay_cash_chip'),
                              label: 'Cash'.tr,
                              icon: Icons.payments_outlined,
                              selected: isCashFull,
                              accent: SemanticColors.of(context).revenue,
                              onTap: () {
                                Haptics.selection();
                                if (price > 0) {
                                  _received.text = groupedNumber(
                                    price,
                                    decimals: Money.decimals(_receiveCurrency),
                                  );
                                }
                              },
                            ),
                            _SalePayQuickChip(
                              chipKey: const ValueKey('sale_pay_credit_chip'),
                              label: 'Credit'.tr,
                              icon: Icons.schedule_rounded,
                              selected: isCredit,
                              accent: SemanticColors.of(context).warning,
                              onTap: () {
                                Haptics.selection();
                                _received.text = '0';
                              },
                            ),
                            _SalePayQuickChip(
                              chipKey: const ValueKey('sale_pay_half_chip'),
                              label: '50% deposit'.tr,
                              icon: Icons.pie_chart_outline_rounded,
                              selected: isHalf,
                              accent: SemanticColors.of(context).primary,
                              onTap: () {
                                Haptics.selection();
                                if (price > 0) {
                                  _received.text = groupedNumber(
                                    halfPrice,
                                    decimals: Money.decimals(_receiveCurrency),
                                  );
                                }
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  ListenableBuilder(
                    listenable: Listenable.merge([_price, _received]),
                    builder: (context, _) {
                      final price = parseAmount(_price.text);
                      final remaining =
                          (_currency == _receiveCurrency && price > 0)
                          ? price - parseAmount(_received.text)
                          : null;
                      if (remaining == null) return const SizedBox.shrink();
                      // In the main section, under the payment chips —
                      // never behind More details: a partial/credit sale
                      // must show the outstanding debt where the payment
                      // type was chosen.
                      return Padding(
                        key: const ValueKey('sale_outstanding_line'),
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          children: [
                            Icon(
                              remaining <= 0
                                  ? Icons.check_circle_rounded
                                  : Icons.info_outline_rounded,
                              size: 15,
                              color: remaining <= 0
                                  ? SemanticColors.of(context).revenue
                                  : SemanticColors.of(context).warning,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                remaining <= 0
                                    ? 'Paid in full'.tr
                                    : 'The remaining balance will be recorded as customer debt: {amount}'
                                          .trArgs({
                                            'amount': Money.text(
                                              remaining,
                                              currency: _currency,
                                            ),
                                          }),
                                style: TextStyle(
                                  fontSize: FontSizes.caption,
                                  color: remaining <= 0
                                      ? SemanticColors.of(context).revenue
                                      : SemanticColors.of(context).warning,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 14),
              ],

              Semantics(
                button: true,
                expanded: _detailsExpanded,
                child: CardBox(
                  key: const ValueKey('sale_details_toggle'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  onTap: () => setState(
                    () => _detailsExpanded = !_detailsExpanded,
                  ),
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: Taps.minHeight,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'More details'.tr,
                              style: const TextStyle(
                                fontSize: FontSizes.body,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          AnimatedRotation(
                            turns: _detailsExpanded ? 0.5 : 0,
                            duration: Motion.adaptive(
                              context,
                              Motion.expand,
                            ),
                            child: const Icon(
                              Icons.expand_more_rounded,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: Motion.adaptive(context, Motion.expand),
                curve: Curves.easeOut,
                alignment: Alignment.topCenter,
                child: Visibility(
                  visible: _detailsExpanded,
                  // Keep hidden fields in the form so validation and
                  // entered values survive collapsing the section.
                  maintainState: true,
                  maintainAnimation: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                  AppTextField(
                    controller: _title,
                    label: 'Service name'.tr,
                    hint: 'e.g. 1-month unlimited - 2 devices'.tr,
                    icon: Icons.vpn_key_outlined,
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? 'Enter a service name'
                        : null,
                  ),
                  const SizedBox(height: 14),

                  SelectField<String>(
                    label: 'Currency'.tr,
                    value: _currency,
                    items: currencies.map((c) => c.code).toList(),
                    labelOf: (code) => Money.symbol(code),
                    onChanged: (code) => setState(() {
                      _currency = code ?? _currency;
                      _receiveCurrency = _currency;
                    }),
                  ),
                  const SizedBox(height: 14),

                  // ---------- Duration ----------
                  CardBox(
                    child: Column(
                      children: [
                        JalaliDateField(
                          label: 'Start date'.tr,
                          value: _start,
                          onChanged: (d) => setState(() {
                            _start = d;
                            if (!_manualEnd) _end = _computeEnd();
                          }),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Text(
                              'Duration:'.tr,
                              style: TextStyle(
                                fontSize: FontSizes.body,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 10),
                            IconButton.outlined(
                              onPressed: _durationValue > 1
                                  ? () => setState(() {
                                      _durationValue--;
                                      _manualEnd = false;
                                      _end = _computeEnd();
                                    })
                                  : null,
                              icon: const Icon(Icons.remove_rounded, size: 18),
                              style: IconButton.styleFrom(
                                fixedSize: const Size(Taps.icon, Taps.icon),
                                padding: EdgeInsets.zero,
                              ),
                            ),
                            Expanded(
                              child: Center(
                                child: Text(
                                  '${Fmt.number(_durationValue)} ${(_unitIsMonth ? 'month' : 'day').tr}',
                                  style: const TextStyle(
                                    fontSize: FontSizes.body,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                            // A subscription longer than five years (60 months or
                            // ~1825 days) is almost certainly a mistake — a slip
                            // of the finger on the plus button. Capping it avoids
                            // absurd dates while still allowing every realistic
                            // plan length.
                            IconButton.outlined(
                              onPressed:
                                  (_unitIsMonth
                                      ? _durationValue >= 60
                                      : _durationValue >= 1825)
                                  ? null
                                  : () => setState(() {
                                      _durationValue++;
                                      _manualEnd = false;
                                      _end = _computeEnd();
                                    }),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              style: IconButton.styleFrom(
                                fixedSize: const Size(Taps.icon, Taps.icon),
                                padding: EdgeInsets.zero,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        AppSegmented<bool>(
                          segments: [
                            ButtonSegment(value: true, label: Text('month'.tr)),
                            ButtonSegment(value: false, label: Text('day'.tr)),
                          ],
                          selected: {_unitIsMonth},
                          onSelectionChanged: (s) => setState(() {
                            _unitIsMonth = s.first;
                            _manualEnd = false;
                            _end = _computeEnd();
                          }),
                        ),
                        const SizedBox(height: 12),
                        JalaliDateField(
                          label: 'End date (editable)'.tr,
                          value: _end,
                          helper: '{days} days'.trArgs({
                            'days': Fmt.number(
                              _end.difference(J.dateOnly(_start)).inDays + 1,
                            ),
                          }),
                          onChanged: (d) => setState(() {
                            _end = d;
                            _manualEnd = true;
                          }),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // ---------- Data volume (optional) ----------
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: AppTextField(
                          controller: _dataLimit,
                          label: 'Total volume',
                          hint: 'Optional, e.g. 50',
                          suffix: 'GB',
                          icon: Icons.data_usage_rounded,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) {
                              return _usedVolume.text.trim().isEmpty
                                  ? null
                                  : 'Enter the total volume first';
                            }
                            final parsed = tryParseDecimalQuantity(v);
                            return parsed == null ||
                                    !parsed.isFinite ||
                                    parsed <= 0
                                ? 'Enter a valid volume in GB'
                                : null;
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AppTextField(
                          controller: _usedVolume,
                          label: 'Used volume',
                          hint: 'Optional, e.g. 42.5',
                          suffix: 'GB',
                          icon: Icons.speed_rounded,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          validator: (v) {
                            if (v == null || v.trim().isEmpty) return null;
                            final parsed = tryParseDecimalQuantity(v);
                            if (parsed == null || !parsed.isFinite || parsed < 0) {
                              return 'Enter a valid volume in GB';
                            }
                            return _dataLimit.text.trim().isEmpty
                                ? 'Enter the total volume first'
                                : null;
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  if (!isEdit) ...[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: AmountField(
                              controller: _received,
                              label: 'Received now'.tr,
                              currency: _receiveCurrency,
                              textInputAction: TextInputAction.next,
                              // Empty means nothing received yet; anything
                              // else must parse (it used to save as 0).
                              validator: (v) {
                                final text = (v ?? '').trim();
                                if (text.isEmpty) return null;
                                final parsed = tryParseAmount(text);
                                return parsed == null || parsed < 0
                                    ? 'Enter an amount'
                                    : null;
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 112,
                            child: SelectField<String>(
                              label: 'Currency'.tr,
                              value: _receiveCurrency,
                              items: currencies.map((c) => c.code).toList(),
                              labelOf: (code) => Money.symbol(code),
                              onChanged: (code) => setState(
                                () => _receiveCurrency = code ?? _receiveCurrency,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      AccountSelectorSection(
                        repo: repo,
                        categoryKind: TxnKind.income,
                        scope: TxnScope.business,
                        selectedCategoryId:
                            _categoryId ??
                            repo.defaultCategoryId(
                              TxnKind.income,
                              scope: TxnScope.business,
                            ),
                        shortcuts: repo.shortcutCategories(
                          TxnKind.income,
                          scope: TxnScope.business,
                        ),
                        onSelectCategory: (c) => setState(() => _categoryId = c.id),
                      ),
                      const SizedBox(height: 14),

                  ],

                  AppTextField(
                    controller: _note,
                    label: 'Note'.tr,
                    icon: Icons.notes_rounded,
                    maxLines: 2,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _autoRenew,
                    onChanged: (v) => setState(() => _autoRenew = v),
                    title: Text(
                      'Auto-renew'.tr,
                      style: TextStyle(fontSize: FontSizes.body),
                    ),
                    subtitle: Text(
                      'Reminder only'.tr,
                      style: TextStyle(fontSize: FontSizes.caption),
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
    ));
  }
}

/// Where this form's values came from, and what still needs the
/// user's decision. The panel facts are prefilled, never trusted
/// silently: amount and payment are always checked here.
class _RecordSaleBanner extends StatelessWidget {
  const _RecordSaleBanner({required this.prefill});

  final RecordSalePrefill prefill;

  @override
  Widget build(BuildContext context) {
    final event = prefill.event;
    final lines = <String>[
      'Filled from the sales link for {username}. Check the amount '
              'and payment before saving.'
          .trArgs({'username': event.username}),
      if (prefill.customerAmbiguous)
        'More than one customer matches this username. Select the '
                'right one.'
            .tr,
      if (prefill.plan == null)
        'No saved plan matches this template exactly. Select a plan '
                'or enter the amount.'
            .tr,
    ];
    return CardBox(
      key: const ValueKey('record_sale_banner'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.link_rounded,
            size: 20,
            color: SemanticColors.of(context).primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      line,
                      style: const TextStyle(
                        fontSize: FontSizes.caption,
                        height: 1.6,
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

class _SalePayQuickChip extends StatelessWidget {
  const _SalePayQuickChip({
    this.chipKey,
    required this.label,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final Key? chipKey;
  final String label;
  final IconData icon;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => AppChip(
    key: chipKey,
    label: Text(label),
    icon: icon,
    selected: selected,
    accent: accent,
    onTap: onTap,
  );
}
