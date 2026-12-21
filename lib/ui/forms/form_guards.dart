import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../core/localization.dart';
import '../../core/money.dart';
import '../widgets/widgets.dart';

/// Unsaved-changes guard for the full-page forms (transaction, sale,
/// contact, plan).
///
/// A back swipe or the system back button used to throw a half-filled
/// form away silently — easy to do by accident with an edge swipe in RTL.
/// The form describes its current values in [formSnapshot]; once they
/// differ from the values it opened with, leaving asks for confirmation.
///
/// Saving is unaffected: forms close themselves with `Navigator.pop`,
/// which a [PopScope] does not block.
mixin UnsavedChangesGuard<T extends StatefulWidget> on State<T> {
  List<Object?>? _baseline;
  bool _lastDirty = false;
  bool _leaving = false;

  /// The form's editable values, in a fixed order. Compared element by
  /// element with `==`, so use ids and plain values, not objects with
  /// identity equality.
  List<Object?> formSnapshot();

  /// Records the current values as the unchanged state. Call at the end
  /// of `initState`, once the form has been filled.
  void markFormPristine() {
    _baseline = formSnapshot();
    _lastDirty = false;
  }

  /// Rebuild when typing in these fields flips the form between clean
  /// and changed (other inputs already rebuild through `setState`).
  /// The controllers belong to the form, which disposes them.
  void watchFormFields(Iterable<Listenable> fields) {
    for (final field in fields) {
      field.addListener(_onFieldChanged);
    }
  }

  bool get isFormDirty {
    final baseline = _baseline;
    if (baseline == null || _leaving) return false;
    return !listEquals(baseline, formSnapshot());
  }

  void _onFieldChanged() {
    if (!mounted) return;
    final dirty = isFormDirty;
    if (dirty != _lastDirty) setState(() => _lastDirty = dirty);
  }

  /// Wraps the form's page in a [PopScope] that confirms before
  /// discarding changes.
  Widget guardUnsavedChanges({required Widget child}) {
    final dirty = isFormDirty;
    _lastDirty = dirty;
    return PopScope<Object?>(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        final discard = await confirmDialog(
          context,
          title: 'Discard changes?',
          message: 'Your changes have not been saved. Leave and lose them?',
          okLabel: 'Discard',
          cancelLabel: 'Keep editing',
          danger: true,
        );
        if (!discard || !mounted) return;
        _leaving = true;
        navigator.pop(result);
      },
      child: child,
    );
  }
}

/// Asks before recording a payment larger than the price it settles: the
/// extra [extra] stays on the contact's balance as credit. Shared by the
/// transaction and sale forms.
Future<bool> confirmOverpayment(
  BuildContext context, {
  required double extra,
  required String currency,
}) => confirmDialog(
  context,
  title: 'More than the amount',
  message: 'The extra {amount} will stay on the contact balance as credit. Record it anyway?'
      .trArgs({'amount': Money.text(extra, currency: currency)}),
  okLabel: 'Record',
);
