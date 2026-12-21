import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/format_utils.dart';
import '../../core/haptics.dart';
import '../../core/localization.dart';
import '../../core/money.dart';
import '../../data/models.dart';
import '../../data/repository.dart';
import '../design.dart';
import '../motion_kit.dart';
import '../widgets/widgets.dart';

/// Which side of zero the corrected balance should land on.
enum _BalanceState { debtor, settled, creditor }

/// Correct a customer's balance to a target amount.
///
/// The sheet only collects the target; the repository records one
/// adjustment entry for the difference, so the fix stays visible and
/// deletable in the customer's history and never masquerades as a
/// sale, a receipt, or cash.
Future<bool> showBalanceAdjustmentSheet(
  BuildContext context, {
  required Customer customer,
}) async {
  final res = await showLedgerSheet<bool>(
    context,
    builder: (_) => _BalanceAdjustmentSheet(customer: customer),
  );
  return res ?? false;
}

class _BalanceAdjustmentSheet extends StatefulWidget {
  const _BalanceAdjustmentSheet({required this.customer});

  final Customer customer;

  @override
  State<_BalanceAdjustmentSheet> createState() =>
      _BalanceAdjustmentSheetState();
}

class _BalanceAdjustmentSheetState extends State<_BalanceAdjustmentSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late _BalanceState _state;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final repo = context.read<AppRepository>();
    final balance = repo.balanceOf(widget.customer);
    _state = balance.abs() < 0.5
        ? _BalanceState.settled
        : balance > 0
        ? _BalanceState.debtor
        : _BalanceState.creditor;
    if (balance.abs() >= 0.5) {
      _amount.text = groupedNumber(
        balance.abs(),
        decimals: Money.decimals(repo.settings.baseCurrency),
      );
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  /// Target balance, or null when the amount does not parse or is not
  /// positive on the debtor/creditor side (zero there is "settled").
  double? get _target {
    if (_state == _BalanceState.settled) return 0;
    final parsed = tryParseAmount(_amount.text);
    if (parsed == null || !parsed.isFinite || parsed <= 0) return null;
    return _state == _BalanceState.debtor ? parsed : -parsed;
  }

  Future<void> _save() async {
    if (_busy) return; // Double-tap guard.
    final target = _target;
    if (target == null) return;
    Haptics.confirm();
    // Resolved before the await so nothing reads the context after it.
    final repo = context.read<AppRepository>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final txn = await repo.adjustCustomerBalance(
        widget.customer,
        target,
        note: _note.text,
      );
      if (!mounted) return;
      if (txn != null) {
        // Undo deletes the correction row, which restores the old
        // balance exactly — no compensating entry needed.
        showMessengerSnack(
          messenger,
          'Balance adjusted',
          actionLabel: 'Undo',
          onAction: () => repo.deleteTxn(txn.id),
        );
      }
      navigator.pop(txn != null);
    } catch (_) {
      showMessengerSnack(
        messenger,
        'Saving failed. Please try again.',
        error: true,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<AppRepository>();
    final theme = Theme.of(context);
    final semantic = SemanticColors.of(context);
    final balance = repo.balanceOf(widget.customer);
    final settledNow = balance.abs() < 0.5;
    final statusLabel = settledNow
        ? 'Settled'
        : balance > 0
        ? 'Debtor'
        : 'Creditor';
    final target = _target;
    final diff = target == null ? null : target - balance;
    // Same half-unit threshold the repository uses for a no-op.
    final canConfirm = !_busy && diff != null && diff.abs() >= 0.5;

    final String preview;
    if (diff == null) {
      preview = 'Enter an amount'.tr;
    } else if (diff.abs() < 0.5) {
      preview = 'Balance stays the same'.tr;
    } else if (diff > 0) {
      preview = 'Debt will increase by {amount}'.trArgs({
        'amount': Money.text(diff),
      });
    } else {
      preview = 'Debt will decrease by {amount}'.trArgs({
        'amount': Money.text(-diff),
      });
    }

    return Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(Radii.sheet),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: Insets.md),
            Row(
              children: [
                Icon(
                  Icons.balance_rounded,
                  size: 20,
                  color: semantic.muted,
                ),
                const SizedBox(width: Insets.sm),
                Expanded(
                  child: Text(
                    'Balance adjustment'.tr,
                    style: const TextStyle(
                      fontSize: FontSizes.title,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Insets.xs),
            Text(
              '${'Current balance'.tr}: '
              '${Money.text(balance.abs())} • ${statusLabel.tr}',
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: semantic.muted,
              ),
            ),
            const SizedBox(height: Insets.lg),
            AppSegmented<_BalanceState>(
              segments: [
                ButtonSegment(
                  value: _BalanceState.debtor,
                  label: Text('Debtor'.tr),
                ),
                ButtonSegment(
                  value: _BalanceState.settled,
                  label: Text('Settled'.tr),
                ),
                ButtonSegment(
                  value: _BalanceState.creditor,
                  label: Text('Creditor'.tr),
                ),
              ],
              selected: {_state},
              onSelectionChanged: (s) {
                Haptics.selection();
                setState(() => _state = s.first);
              },
            ),
            const SizedBox(height: Insets.lg),
            AmountField(
              key: const ValueKey('balance_adjustment_amount'),
              controller: _amount,
              label: 'New balance',
              currency: repo.settings.baseCurrency,
              // Settled forces the target to zero, so the amount has
              // nothing to say until another state is picked.
              enabled: _state != _BalanceState.settled,
              validator: (_) => null,
              textInputAction: TextInputAction.next,
              onChanged: () => setState(() {}),
            ),
            const SizedBox(height: Insets.sm),
            Semantics(
              liveRegion: true,
              child: Text(
                preview,
                key: const ValueKey('balance_adjustment_preview'),
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: canConfirm ? semantic.primary : semantic.muted,
                ),
              ),
            ),
            const SizedBox(height: Insets.xs),
            Text(
              'This only corrects the balance. It is not counted as income, expense, or cash.'
                  .tr,
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: semantic.muted,
              ),
            ),
            const SizedBox(height: Insets.md),
            AppTextField(
              controller: _note,
              label: 'Description (optional)',
              icon: Icons.notes_rounded,
              textInputAction: TextInputAction.done,
            ),
            const SizedBox(height: Insets.lg),
            FilledButton.icon(
              key: const ValueKey('balance_adjustment_confirm'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(Taps.minHeight),
              ),
              onPressed: canConfirm ? _save : null,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.balance_rounded, size: 18),
              label: Text((_busy ? 'Saving…' : 'Confirm adjustment').tr),
            ),
          ],
        ),
      ),
    );
  }
}
