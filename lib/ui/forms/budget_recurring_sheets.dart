import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/format_utils.dart';
import '../../core/jalali_utils.dart';
import '../../core/localization.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../../data/store.dart';
import '../design.dart';
import '../widgets/widgets.dart';

/// Editors for the personal-finance helpers that outlived the old
/// PersonalPage: monthly budgets and recurring transactions. The dashboard
/// absorbed the page itself (Personal is its first scope), and Settings
/// manages both lists; these sheets are what both surfaces open.

class BudgetEditSheet extends StatefulWidget {
  const BudgetEditSheet({super.key, this.initial});

  final Budget? initial;

  @override
  State<BudgetEditSheet> createState() => _BudgetSheetState();
}

class _BudgetSheetState extends State<BudgetEditSheet> {
  final _limit = TextEditingController();
  String? _categoryId;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    final b = widget.initial;
    _categoryId = b?.categoryId;
    _enabled = b?.enabled ?? true;
    _limit.text = b == null ? '' : groupedNumber(b.limit);
  }

  @override
  void dispose() {
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final cats = repo.categories
        .where((c) => c.kind == TxnKind.expense && c.scope == TxnScope.personal)
        .toList();
    // Rebuilt on every keystroke through the field's `onChanged`, so the
    // save button and its hint track the form as it is filled in.
    final canSave = _categoryId != null && parseAmount(_limit.text) > 0;
    // Material, not a decorated Container: the SwitchListTile inside paints
    // its ink on the nearest Material, which a DecoratedBox would hide.
    return Material(
      color: Theme.of(context).cardColor,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHandle(),
              const SizedBox(height: 16),
              Text(
                (widget.initial == null ? 'New budget' : 'Edit budget').tr,
                style: const TextStyle(
                  fontSize: FontSizes.title,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              SelectField<Category>(
                label: 'Category'.tr,
                value: cats.where((c) => c.id == _categoryId).firstOrNull,
                items: cats,
                labelOf: (c) => c.name.tr,
                onChanged: (c) => setState(() => _categoryId = c?.id),
              ),
              const SizedBox(height: 12),
              AmountField(
                controller: _limit,
                label: 'Monthly limit'.tr,
                onChanged: () => setState(() {}),
              ),
              const SizedBox(height: 8),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Active'.tr,
                  style: const TextStyle(fontSize: FontSizes.body),
                ),
                subtitle: Text(
                  'Disabled budgets are hidden from the list'.tr,
                  style: const TextStyle(fontSize: FontSizes.caption),
                ),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              const SizedBox(height: 12),
              // A budget needs a category and a limit. The button used to stay
              // live and then return without a word when one of them was
              // missing: the sheet simply refused to close and nothing on screen
              // said why. Now it is disabled while the form is incomplete, and
              // the line under it names what is missing.
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed: canSave
                        ? () async {
                            final limit = parseAmount(_limit.text);
                            // Editing keeps the stored id and scope instead of
                            // rebuilding the budget from scratch.
                            final initial = widget.initial;
                            final b = initial == null
                                ? Budget(
                                    id: LocalStore.newId(),
                                    categoryId: _categoryId!,
                                    limit: limit,
                                    enabled: _enabled,
                                  )
                                : initial.copyWith(
                                    categoryId: _categoryId!,
                                    limit: limit,
                                    enabled: _enabled,
                                  );
                            if (initial == null) {
                              await repo.addBudget(b);
                            } else {
                              await repo.updateBudget(b);
                            }
                            if (context.mounted) Navigator.pop(context);
                          }
                        : null,
                    child: Text('Save'.tr),
                  ),
                  if (!canSave)
                    ActionHint(
                      (_categoryId == null
                              ? 'Pick a category first'
                              : 'Enter an amount')
                          .tr,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// ---------------- Recurring rule sheet ----------------
class RecurringEditSheet extends StatefulWidget {
  const RecurringEditSheet({super.key, this.initial});

  final RecurringRule? initial;

  @override
  State<RecurringEditSheet> createState() => _RecurringSheetState();
}

class _RecurringSheetState extends State<RecurringEditSheet> {
  final _title = TextEditingController();
  final _amount = TextEditingController();
  TxnKind _kind = TxnKind.expense;
  RecurringPeriod _period = RecurringPeriod.monthly;
  int _dayOfMonth = 1;
  String? _categoryId;
  late DateTime _start;
  DateTime? _end;
  bool _enabled = true;

  @override
  void initState() {
    super.initState();
    final r = widget.initial;
    _title.text = r?.title ?? '';
    _amount.text = r == null ? '' : groupedNumber(r.amount);
    _kind = r?.kind ?? TxnKind.expense;
    _period = r?.period ?? RecurringPeriod.monthly;
    _dayOfMonth = r?.dayOfMonth ?? 1;
    _categoryId = r?.categoryId;
    _start = r?.startDate ?? DateTime.now();
    _end = r?.endDate;
    _enabled = r?.enabled ?? true;
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final cats = repo.categories
        .where(
          (c) =>
              c.scope == TxnScope.personal &&
              c.kind ==
                  (_kind == TxnKind.income ? TxnKind.income : TxnKind.expense),
        )
        .toList();
    // Material, not a decorated Container: the SwitchListTile inside paints
    // its ink on the nearest Material, which a DecoratedBox would hide.
    return Material(
      color: Theme.of(context).cardColor,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHandle(),
              const SizedBox(height: 16),
              Text(
                (widget.initial == null ? 'New rule' : 'Edit rule').tr,
                style: const TextStyle(
                  fontSize: FontSizes.title,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              AppTextField(
                controller: _title,
                label: 'Title'.tr,
                hint: 'e.g. Home rent'.tr,
                icon: Icons.title_rounded,
              ),
              const SizedBox(height: 12),
              AmountField(controller: _amount),
              const SizedBox(height: 12),
              AppSegmented<TxnKind>(
                segments: [
                  ButtonSegment(
                    value: TxnKind.expense,
                    label: Text('Expense'.tr),
                  ),
                  ButtonSegment(
                    value: TxnKind.income,
                    label: Text('Income'.tr),
                  ),
                ],
                selected: {_kind},
                // Flipping the direction must not keep a category of the
                // other direction on the saved rule.
                onSelectionChanged: (s) => setState(() {
                  _kind = s.first == TxnKind.income
                      ? TxnKind.income
                      : TxnKind.expense;
                  final list = repo.categories
                      .where(
                        (c) =>
                            c.scope == TxnScope.personal &&
                            c.kind ==
                                (_kind == TxnKind.income
                                    ? TxnKind.income
                                    : TxnKind.expense),
                      )
                      .toList();
                  if (_categoryId != null &&
                      !list.any((c) => c.id == _categoryId)) {
                    _categoryId = null;
                  }
                }),
              ),
              const SizedBox(height: 12),
              SelectField<Category>(
                label: 'Category'.tr,
                value: cats.where((c) => c.id == _categoryId).firstOrNull,
                items: cats,
                labelOf: (c) => c.name,
                clearable: true,
                onChanged: (c) => setState(() => _categoryId = c?.id),
              ),
              const SizedBox(height: 12),
              SelectField<RecurringPeriod>(
                label: 'Repeat interval'.tr,
                value: _period,
                items: RecurringPeriod.values,
                labelOf: (p) => p.label,
                onChanged: (p) => setState(() => _period = p ?? _period),
              ),
              if (_period == RecurringPeriod.monthly) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text(
                      'Day of month:'.tr,
                      style: TextStyle(fontSize: FontSizes.caption),
                    ),
                    const SizedBox(width: 10),
                    DropdownButton<int>(
                      value: _dayOfMonth,
                      items: [
                        for (var d = 1; d <= 31; d++)
                          DropdownMenuItem(
                            value: d,
                            child: Text(Fmt.ordinal(d)),
                          ),
                      ],
                      onChanged: (v) => setState(() => _dayOfMonth = v ?? 1),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              JalaliDateField(
                label: 'Start'.tr,
                value: _start,
                onChanged: (d) => setState(() => _start = d),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _end == null
                          ? 'End: Never'.tr
                          : 'End: {date}'.trArgs({'date': J.d(_end!)}),
                      style: const TextStyle(fontSize: FontSizes.caption),
                    ),
                  ),
                  if (_end != null)
                    TextButton(
                      onPressed: () => setState(() => _end = null),
                      child: Text('Never'.tr),
                    ),
                ],
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Active'.tr,
                  style: TextStyle(fontSize: FontSizes.body),
                ),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              const SizedBox(height: 10),
              // A rule needs a title and an amount. As before, the button used
              // to swallow the tap and say nothing when one of them was
              // missing; now it is disabled until the form is complete and the
              // line under it says what is still needed.
              ListenableBuilder(
                listenable: Listenable.merge([_title, _amount]),
                builder: (context, _) {
                  final hasTitle = _title.text.trim().isNotEmpty;
                  final hasAmount = parseAmount(_amount.text) > 0;
                  final canSave = hasTitle && hasAmount;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FilledButton(
                        onPressed: canSave
                            ? () async {
                                final amount = parseAmount(_amount.text);
                                final repo = context.read<AppRepository>();
                                // Fields this sheet does not edit (scope,
                                // currency, customer, note) are carried over
                                // from the stored rule instead of silently
                                // reset to their defaults.
                                final initial = widget.initial;
                                final r = RecurringRule(
                                  id: initial?.id ?? LocalStore.newId(),
                                  title: _title.text.trim(),
                                  kind: _kind,
                                  amount: amount,
                                  scope: initial?.scope ?? TxnScope.personal,
                                  currency:
                                      initial?.currency ??
                                      repo.settings.baseCurrency,
                                  customerId: initial?.customerId,
                                  note: initial?.note ?? '',
                                  categoryId: _categoryId,
                                  period: _period,
                                  dayOfMonth: _dayOfMonth,
                                  startDate: _start,
                                  endDate: _end,
                                  enabled: _enabled,
                                  lastPosted: initial?.lastPosted,
                                );
                                if (initial == null) {
                                  await repo.addRecurring(r);
                                } else {
                                  await repo.updateRecurring(r);
                                }
                                if (context.mounted) Navigator.pop(context);
                              }
                            : null,
                        child: Text('Save'.tr),
                      ),
                      if (!canSave)
                        ActionHint(
                          (!hasTitle ? 'Enter a title' : 'Enter an amount').tr,
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
