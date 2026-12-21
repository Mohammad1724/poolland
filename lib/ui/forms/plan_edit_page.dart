import 'package:material_ui/material_ui.dart';

import '../design.dart';

import 'package:provider/provider.dart';

import '../../core/format_utils.dart';
import '../../core/money.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../widgets/widgets.dart';

import '../../core/localization.dart';
import 'form_guards.dart';

/// Manage saved sales plans
class PlansPage extends StatelessWidget {
  const PlansPage({super.key});

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: Text('Plans'.tr)),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const PlanEditPage()),
        ),
        icon: const Icon(Icons.add_rounded),
        label: Text('New plan'.tr),
      ),
      body: repo.plans.isEmpty
          ? const EmptyState(
              icon: Icons.local_offer_outlined,
              title: 'No plans yet',
              text: 'Plans are reusable sales templates (for example, “1 month, 50 GB”).\nCreate a plan to record a sale in seconds.',
            )
          : RepaintBoundary(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
                itemCount: repo.plans.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final p = repo.plans[i];
                  return RepaintBoundary(
                    child: CardBox(
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PlanEditPage(existing: p),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(Radii.chip),
                            ),
                            child: Icon(
                              Icons.local_offer_outlined,
                              size: 18,
                              color: SemanticColors.of(context).primary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        p.name.tr,
                                        style: const TextStyle(
                                          fontSize: FontSizes.body,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (p.archived)
                                      TagChip(
                                        'Archived',
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurfaceVariant,
                                        dense: true,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${Money.text(p.price, currency: p.currency)} • ${p.durationLabel}',
                                  style: TextStyle(
                                    fontSize: FontSizes.caption,
                                    color: SemanticColors.of(context).muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (p.archived)
                            IconButton(
                              tooltip: 'Unarchive'.tr,
                              icon: const Icon(
                                Icons.unarchive_outlined,
                                size: 19,
                              ),
                              onPressed: () =>
                                  repo.updatePlan(p.copyWith(archived: false)),
                            ),
                          const Icon(Icons.chevron_right_rounded, size: 20),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }
}

/// Add or edit a plan
class PlanEditPage extends StatefulWidget {
  const PlanEditPage({super.key, this.existing});

  final Plan? existing;

  @override
  State<PlanEditPage> createState() => _PlanEditPageState();
}

class _PlanEditPageState extends State<PlanEditPage>
    with UnsavedChangesGuard {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _price = TextEditingController();
  final _dataLimit = TextEditingController();
  final _note = TextEditingController();
  late String _currency;
  int _duration = 1;
  PlanDurationUnit _unit = PlanDurationUnit.month;
  bool _archived = false;

  bool get isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _currency = context.read<AppRepository>().settings.baseCurrency;
    final p = widget.existing;
    if (p != null) {
      _name.text = p.name;
      _price.text = groupedNumber(
        p.price,
        decimals: Money.decimals(p.currency),
      );
      _currency = p.currency;
      if (p.dataLimitGb != null) {
        _dataLimit.text = groupedNumber(
          p.dataLimitGb!,
          decimals: p.dataLimitGb! == p.dataLimitGb!.roundToDouble() ? 0 : 2,
        );
      }
      _duration = p.durationValue;
      _unit = p.durationUnit;
      _note.text = p.note;
      _archived = p.archived;
    }
    markFormPristine();
    watchFormFields([_name, _price, _dataLimit, _note]);
  }

  @override
  List<Object?> formSnapshot() => [
    _name.text.trim(),
    _price.text.trim(),
    _dataLimit.text.trim(),
    _note.text.trim(),
    _currency,
    _duration,
    _unit,
    _archived,
  ];

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _dataLimit.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_formKey.currentState?.validate() != true) return;
    final repo = context.read<AppRepository>();
    final price = parseAmount(_price.text);
    final dataLimit = _dataLimit.text.trim().isEmpty
        ? null
        : tryParseDecimalQuantity(_dataLimit.text);
    final base = Plan(
      id: widget.existing?.id ?? '',
      name: _name.text.trim(),
      price: price,
      currency: _currency,
      durationValue: _duration,
      durationUnit: _unit,
      note: _note.text.trim(),
      archived: _archived,
      dataLimitGb: dataLimit,
    );
    // Resolved before the write: the page pops itself right after it, and
    // the confirmation has to outlive the page.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    if (isEdit) {
      await repo.updatePlan(base);
    } else {
      await repo.addPlan(base);
    }
    if (!mounted) return;
    navigator.pop();
    showMessengerSnack(messenger, isEdit ? 'Plan updated' : 'Plan added');
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    return guardUnsavedChanges(child: Scaffold(
      appBar: AppBar(
        title: Text((isEdit ? 'Edit plan' : 'New plan').tr),
        actions: [
          if (isEdit)
            IconButton(
              tooltip: 'Delete'.tr,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                final inUse = repo.subscriptions.any(
                  (subscription) => subscription.planId == widget.existing!.id,
                );
                final ok = await confirmDialog(
                  context,
                  title: inUse ? 'Archive plan'.tr : 'Delete plan'.tr,
                  message: inUse
                      ? 'This plan is used by existing subscriptions. It will be archived so renewals keep the correct duration.'
                            .tr
                      : 'Delete this plan? Existing sales will not be changed.'
                            .tr,
                  danger: !inUse,
                  okLabel: inUse ? 'Archive'.tr : 'Delete'.tr,
                );
                if (!ok) return;
                await repo.deletePlan(widget.existing!.id);
                if (!context.mounted) return;
                Navigator.pop(context);
              },
            ),
        ],
      ),
      bottomNavigationBar: FormActionBar(
        label: isEdit ? 'Save' : 'Add plan',
        onPressed: _save,
      ),
      body: Form(
        key: _formKey,
        child: FormPageContent(
          maxWidth: 760,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              AppTextField(
                controller: _name,
                label: 'Plan name'.tr,
                hint: 'e.g. 1 month, 50 GB'.tr,
                icon: Icons.label_outline_rounded,
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Enter a name' : null,
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: AmountField(
                      controller: _price,
                      label: 'Price'.tr,
                      currency: _currency,
                      textInputAction: TextInputAction.next,
                      validator: (_) => null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 112,
                    child: SelectField<String>(
                      label: 'Currency'.tr,
                      value: _currency,
                      items: repo.settings.currencies
                          .map((c) => c.code)
                          .toList(),
                      labelOf: (c) => Money.symbol(c),
                      onChanged: (c) =>
                          setState(() => _currency = c ?? _currency),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                'Duration'.tr,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  IconButton.outlined(
                    onPressed: _duration > 1
                        ? () => setState(() => _duration--)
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
                        Fmt.number(_duration),
                        style: const TextStyle(
                          fontSize: FontSizes.title,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  IconButton.outlined(
                    // A plan longer than five years is almost certainly a
                    // mistake — a slip of the finger on the plus button.
                    onPressed:
                        (_unit == PlanDurationUnit.month && _duration >= 60) ||
                            (_unit == PlanDurationUnit.day && _duration >= 1825)
                        ? null
                        : () => setState(() => _duration++),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    style: IconButton.styleFrom(
                      fixedSize: const Size(Taps.icon, Taps.icon),
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              AppSegmented<PlanDurationUnit>(
                segments: [
                  ButtonSegment(
                    value: PlanDurationUnit.month,
                    label: Text('month'.tr),
                  ),
                  ButtonSegment(
                    value: PlanDurationUnit.day,
                    label: Text('day'.tr),
                  ),
                ],
                selected: {_unit},
                onSelectionChanged: (s) => setState(() => _unit = s.first),
              ),
              const SizedBox(height: 14),
              AppTextField(
                controller: _dataLimit,
                label: 'Total volume',
                hint: 'Optional, e.g. 50',
                suffix: 'GB',
                icon: Icons.data_usage_rounded,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                validator: (v) {
                  if (v == null || v.trim().isEmpty) return null;
                  final parsed = tryParseDecimalQuantity(v);
                  return parsed == null || !parsed.isFinite || parsed <= 0
                      ? 'Enter a valid volume in GB'
                      : null;
                },
              ),
              const SizedBox(height: 16),
              AppTextField(
                controller: _note,
                label: 'Description (optional)'.tr,
                maxLines: 2,
              ),
              if (isEdit) ...[
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _archived,
                  onChanged: (v) => setState(() => _archived = v),
                  title: Text(
                    'Archived (inactive)'.tr,
                    style: const TextStyle(fontSize: FontSizes.body),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ));
  }
}
