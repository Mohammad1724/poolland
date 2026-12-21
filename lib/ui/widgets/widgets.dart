import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../core/haptics.dart';
import '../../core/jalali_utils.dart';
import '../../core/money.dart';
import '../../data/models.dart';
import '../design.dart';
import '../motion_kit.dart';
import 'date_picker.dart';

import '../../core/localization.dart';

/// ---------------- Amount display ----------------
class MoneyText extends StatelessWidget {
  const MoneyText(
    this.amount, {
    super.key,
    this.currency,
    this.style,
    this.signed = false,
    this.withSymbol = true,
    this.compact = false,
    this.positiveColor,
    this.negativeColor,
    this.maxLines,
    this.overflow,
    this.softWrap = true,
  });

  final num amount;

  /// Null means the configured base currency (summary amounts).
  final String? currency;
  final TextStyle? style;
  final bool signed;
  final bool withSymbol;
  final bool compact;
  final Color? positiveColor;
  final Color? negativeColor;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool softWrap;

  @override
  Widget build(BuildContext context) {
    Color? color = style?.color;
    if (signed && amount != 0) {
      // An explicit style colour wins over the signed default: a
      // debtor's positive balance is rose, not revenue green. Only
      // an explicit positive/negative colour overrides the style.
      final explicit = amount > 0 ? positiveColor : negativeColor;
      if (explicit != null) {
        color = explicit;
      } else if (color == null) {
        color = amount > 0
            ? SemanticColors.of(context).revenue
            : SemanticColors.of(context).expense;
      }
    }
    return Text(
      Money.text(
        amount,
        currency: currency,
        withSymbol: withSymbol,
        signed: signed,
        compact: compact,
      ),
      textDirection: Money.isPersian ? TextDirection.rtl : TextDirection.ltr,
      maxLines: maxLines,
      overflow: overflow,
      softWrap: softWrap,
      style: style?.copyWith(color: color) ?? TextStyle(color: color),
    );
  }
}

/// ---------------- Card ----------------
class CardBox extends StatelessWidget {
  const CardBox({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.onTap,
    this.onLongPress,
  });

  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(Radii.card),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}


/// Customer avatar used everywhere a customer appears (list, detail):
/// first letters of first + last name (a single initial made half the
/// list read «ا»/«ع»), tinted from the dashboard donut palette by a
/// stable hash of the name, so the same customer keeps the same
/// colour across the whole app.
class CustomerAvatar extends StatelessWidget {
  const CustomerAvatar({super.key, required this.name, this.radius = 20});

  final String name;
  final double radius;

  /// Single first letter: two initials joined into a fake word
  /// («اس»/«چک») on the phone, however they were separated. Names
  /// starting with ا/آ keep their first two letters («اب» for
  /// ابوطالب): a lone ا is just a vertical stroke that reads as the
  /// Latin letter I, and ا never joins forward, so «اب» stays two
  /// clean letter shapes instead of a fake word.
  static String initialsOf(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '؟';
    final chars = trimmed.characters;
    final first = chars.first;
    if ('اآأإ'.contains(first) && chars.length > 1) {
      final second = chars.elementAt(1);
      if (second.trim().isNotEmpty) return '$first$second';
    }
    return first.toUpperCase();
  }

  static Color colorOf(String name) {
    var hash = 0;
    for (final unit in name.trim().codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return DonutColors.palette[hash % DonutColors.palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final base = colorOf(name);
    final hsl = HSLColor.fromColor(base);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = hsl
        .withLightness(dark ? hsl.lightness.clamp(0.68, 1.0) : hsl.lightness.clamp(0.0, 0.36))
        .toColor();
    final initials = initialsOf(name);
    return CircleAvatar(
      radius: radius,
      backgroundColor: base.withValues(alpha: dark ? 0.22 : 0.16),
      child: Text(
        initials,
        maxLines: 1,
        style: TextStyle(
          fontSize: FontSizes.title,
          fontWeight: FontWeight.w700,
          color: ink,
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(
    this.title, {
    super.key,
    this.action,
    this.onAction,
    this.icon,
  });

  final String title;
  final String? action;
  final VoidCallback? onAction;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 17, color: SemanticColors.of(context).muted),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              title.tr,
              style: TextStyle(
                fontSize: FontSizes.title,
                fontWeight: FontWeight.w700,
                color: onSurface.withValues(alpha: 0.9),
              ),
            ),
          ),
          if (action != null && onAction != null)
            TextButton(
              onPressed: onAction,
              child: Text(
                action!.tr,
                style: const TextStyle(fontSize: FontSizes.caption),
              ),
            ),
        ],
      ),
    );
  }
}

/// Centers data-entry forms on large screens while remaining full-width on phones.
class FormPageContent extends StatelessWidget {
  const FormPageContent({super.key, required this.child, this.maxWidth = 760});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// A persistent save action for long mobile forms. Keeping the primary action
/// visible avoids scrolling back to the end of a form after editing fields.
///
/// The bar also owns the saving feedback: while [onPressed] is running the
/// button shows a spinner and its label switches to “Saving…”. Taps during
/// that window are ignored, so a nervous double-tap cannot record the same
/// entry twice. If the callback throws, a red snackbar reports the failure
/// instead of silently swallowing it.
class FormActionBar extends StatefulWidget {
  const FormActionBar({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = Icons.check_rounded,
    this.hint,
  });

  final String label;
  final Future<void> Function()? onPressed;
  final IconData icon;

  /// An optional line above the button that says what is still missing.
  ///
  /// A greyed-out button with no reason is a dead end: the user taps it,
  /// nothing happens, and the form gives no clue what to do. The hint
  /// answers that question where the question is asked — right above the
  /// button that refused to act.
  ///
  /// Plain display text: pass an already translated string.
  final String? hint;

  @override
  State<FormActionBar> createState() => _FormActionBarState();
}

class _FormActionBarState extends State<FormActionBar> {
  bool _busy = false;

  Future<void> _handleTap() async {
    final action = widget.onPressed;
    // Ignore taps while a save is already in flight (double-tap guard).
    if (_busy || action == null) return;
    Haptics.confirm();
    // Resolved before the await so nothing below reads the BuildContext.
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      showMessengerSnack(
        messenger,
        'Saving failed. Please try again.',
        error: true,
      );
    } finally {
      // The page usually pops itself after a successful save, so this state
      // may already be disposed by the time the future completes.
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: theme.dividerColor)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.hint != null) ActionHint(widget.hint!),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: widget.onPressed == null ? null : _handleTap,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(widget.icon),
                  label: Text((_busy ? 'Saving…' : widget.label).tr),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One line under a primary button that says what is still missing.
///
/// A disabled button with no reason is a dead end: the user taps it, nothing
/// happens, and the form gives no clue what to do next. The hint names the
/// missing piece instead of leaving the user to guess — which is what the
/// entry forms used to do: the "Record" button stayed grey and silent until
/// an amount was typed, and nothing on screen said why.
///
/// The text is plain display text: pass an already translated string.
class ActionHint extends StatelessWidget {
  const ActionHint(
    this.text, {
    super.key,
    this.icon = Icons.info_outline_rounded,
  });

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: FontSizes.caption,
                height: 1.4,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ---------------- Colored tag ----------------
class TagChip extends StatelessWidget {
  const TagChip(
    this.text, {
    super.key,
    required this.color,
    this.icon,
    this.dense = false,
    this.maxWidth,
  });

  final String text;
  final Color color;
  final IconData? icon;
  final bool dense;
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      text.tr,
      maxLines: 1,
      softWrap: false,
      semanticsLabel: text.tr,
      style: TextStyle(
        fontSize: FontSizes.caption,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    );
    return Container(
      constraints: maxWidth == null
          ? null
          : BoxConstraints(maxWidth: maxWidth!),
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 8 : 10,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      // Bounded parents (a Flexible slot, a Wrap run, a column) cap the
      // chip, so the label must be flexible to ellipsize instead of
      // overflowing the row. Unbounded parents (a plain Row child) give
      // the chip its natural width, where a Flexible would throw.
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: dense ? 13 : 15, color: color),
              const SizedBox(width: 4),
            ],
            if (constraints.hasBoundedWidth)
              Flexible(
                child: FittedBox(fit: BoxFit.scaleDown, child: label),
              )
            else
              label,
          ],
        ),
      ),
    );
  }
}

/// ---------------- Empty state ----------------
class EmptyState extends StatefulWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.text,
    this.actionLabel,
    this.onAction,
    this.onRefresh,
  });

  final IconData icon;
  final String title;
  final String? text;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Pull-to-refresh for empty lists: an empty page must refresh exactly
  /// like a full one, or the user is stuck looking at "nothing here" with
  /// no way to re-check. Null keeps the plain centered layout (sheets,
  /// inline sections) where there is nothing to refresh.
  final Future<void> Function()? onRefresh;

  @override
  State<EmptyState> createState() => _EmptyStateState();
}

class _EmptyStateState extends State<EmptyState> with TickerProviderStateMixin {
  /// Slow breathing of the icon: the empty state stays gently alive.
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  );

  /// One-shot: the dashed ledger line under the icon draws itself.
  late final AnimationController _draw = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool _drawStarted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.ambientOn(context)) {
      if (!_breath.isAnimating) _breath.repeat(reverse: true);
    } else {
      _breath.stop();
      _breath.value = 0;
    }
    // The one-shot dashed-line draw obeys reduced motion too: the line is
    // simply complete instead of drawing itself for 900 ms.
    if (!Motion.on(context)) {
      _draw.stop();
      _draw.value = 1;
    } else if (!_drawStarted) {
      _drawStarted = true;
      _draw.forward();
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    _draw.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final icon = widget.icon;
    final title = widget.title;
    final text = widget.text;
    final actionLabel = widget.actionLabel;
    final onAction = widget.onAction;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scroll = SingleChildScrollView(
          // Always scrollable when refreshable, even though the content
          // fits: the pull gesture needs somewhere to go.
          physics: widget.onRefresh == null
              ? null
              : const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(26),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 440,
              minHeight: constraints.maxHeight.isFinite
                  ? (constraints.maxHeight - 52).clamp(0, double.infinity)
                  : 0,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedBuilder(
                  animation: _breath,
                  builder: (context, child) {
                    final b = Curves.easeInOut.transform(_breath.value);
                    return Opacity(
                      opacity: 1 - 0.14 * b,
                      child: Transform.scale(scale: 1 + 0.05 * b, child: child),
                    );
                  },
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.1),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      icon,
                      size: 34,
                      color: SemanticColors.of(context).primary,
                    ),
                  ),
                ),
                // The dashed rule of a ledger page, drawn in once.
                SizedBox(
                  height: 12,
                  width: 190,
                  child: AnimatedBuilder(
                    animation: _draw,
                    builder: (context, _) => CustomPaint(
                      painter: _DashLinePainter(
                        t: Motion.motionEnabled
                            ? Curves.easeOutCubic.transform(_draw.value)
                            : 1,
                        line: onSurface.withValues(alpha: 0.2),
                        tip: Theme.of(context).colorScheme.primary
                            .withValues(alpha: 0.5),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  title.tr,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: FontSizes.title,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (text != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    text.tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: FontSizes.body,
                      height: 1.6,
                      color: onSurface.withValues(alpha: 0.72),
                    ),
                  ),
                ],
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: 16),
                  FilledButton.tonal(
                    onPressed: onAction,
                    child: Text(actionLabel.tr),
                  ),
                ],
              ],
            ),
          ),
        );
        final onRefresh = widget.onRefresh;
        if (onRefresh == null) return Center(child: scroll);
        return RefreshIndicator(
          onRefresh: onRefresh,
          color: SemanticColors.of(context).primary,
          child: scroll,
        );
      },
    );
  }
}

/// Search input shared by the list pages.
///
/// Keeps search affordances consistent and gives users an explicit, labeled
/// clear action. The controller is owned by the page so its query survives
/// tab changes alongside the filters.
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.semanticLabel,
  });

  final TextEditingController controller;
  final String hint;

  /// Full description for screen readers when the visible hint is
  /// kept short («جست‌وجو…») so it never truncates.
  final String? semanticLabel;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => Semantics(
        label: semanticLabel?.tr,
        textField: true,
        child: TextField(
        controller: controller,
        textInputAction: TextInputAction.search,
        autocorrect: false,
        decoration: InputDecoration(
          hintText: hint.tr,
          hintMaxLines: 1,
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: value.text.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search'.tr,
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                  icon: const Icon(Icons.close_rounded),
                ),
        ),
        onChanged: onChanged,
        onTapOutside: (_) => FocusScope.of(context).unfocus(),
        ),
      ),
    );
  }
}

/// ---------------- Amount field ----------------
class AmountField extends StatelessWidget {
  const AmountField({
    super.key,
    required this.controller,
    this.label = 'Amount',
    this.currency,
    this.autofocus = false,
    this.validator,
    this.onChanged,
    this.livePreview = true,
    this.enabled = true,
    this.allowNegative = false,
    this.textInputAction = TextInputAction.done,
  });

  final TextEditingController controller;
  final String label;

  /// Null means the configured base currency.
  final String? currency;
  final bool autofocus;
  final String? Function(String?)? validator;
  final VoidCallback? onChanged;

  /// Keyboard action button. Pass [TextInputAction.next] when another field
  /// follows, so the user can move on without reaching for the screen.
  final TextInputAction textInputAction;

  /// Shows a live, grouped preview of the entered amount below the field
  /// (e.g. typing `1500000` renders `= 1,500,000 Toman` while typing),
  /// so users always see the value that will actually be saved.
  final bool livePreview;

  /// False greys the field out and removes it from focus/semantics
  /// interaction (e.g. a settled balance forces the amount to zero).
  final bool enabled;

  /// True lets the amount be signed (leading minus, signed keyboard,
  /// zero and negative values pass the default validator). Only for
  /// balances that can genuinely be below zero, e.g. the opening cash
  /// balance of an overdrawn account; ordinary amounts stay unsigned.
  final bool allowNegative;

  @override
  Widget build(BuildContext context) {
    final decimals = Money.decimals(currency ?? Money.baseCurrency);
    final field = TextFormField(
      controller: controller,
      enabled: enabled,
      autofocus: autofocus,
      textInputAction: textInputAction,
      keyboardType: TextInputType.numberWithOptions(
        decimal: true,
        signed: allowNegative,
      ),
      textDirection: TextDirection.ltr,
      inputFormatters: [
        FilteringTextInputFormatter.allow(
          // A misplaced or repeated minus survives the formatter but
          // tryParseAmount rejects it, so it can never save as a
          // silently different amount.
          RegExp(
            allowNegative
                ? r'[-0-9,.\u066C\u066B\u06F0-\u06F9\u0660-\u0669 ]'
                : r'[0-9,.\u066C\u066B\u06F0-\u06F9\u0660-\u0669 ]',
          ),
        ),
      ],
      style: const TextStyle(
        fontSize: FontSizes.headline,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.5,
      ),
      decoration: InputDecoration(
        labelText: label.tr,
        hintText: Money.isPersian ? '۰' : '0',
        suffixText: ' ${Money.symbol(currency ?? Money.baseCurrency)} ',
      ),
      onChanged: (_) => onChanged?.call(),
      validator: (v) {
        if (validator != null) return validator!(v)?.tr;
        final parsed = tryParseAmount(v ?? '');
        if (parsed == null || (!allowNegative && parsed <= 0)) {
          return 'Enter an amount'.tr;
        }
        return null;
      },
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      onEditingComplete: () {
        _groupAmount(controller, decimals);
        // Supplying onEditingComplete turns off Flutter's own focus handling,
        // so advancing to the next field is done by hand here: move from the
        // node that currently has focus, exactly like TextField would.
        if (textInputAction == TextInputAction.next) {
          FocusManager.instance.primaryFocus?.nextFocus();
        } else {
          FocusScope.of(context).unfocus();
        }
      },
      onFieldSubmitted: (_) => _groupAmount(controller, decimals),
    );

    if (!livePreview) return field;

    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final parsed = parseAmount(value.text);
        // The «= ۹۰٬۰۰۰ تومان» line only repeats the field once the
        // digits are grouped; show it while typing ungrouped digits,
        // when it actually confirms the value.
        final grouped = groupedNumber(parsed, decimals: decimals);
        final preview =
            value.text.trim().isNotEmpty &&
                (allowNegative ? parsed != 0 : parsed > 0) &&
                Fmt.normalizeDigits(value.text.trim())
                        .replaceAll('\u066C', ',') !=
                    Fmt.normalizeDigits(grouped).replaceAll('\u066C', ',')
            ? Money.text(parsed, currency: currency ?? Money.baseCurrency)
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            field,
            AnimatedSize(
              duration: const Duration(milliseconds: 160),
              alignment: Alignment.topCenter,
              child: preview == null
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        '= $preview',
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w600,
                          color: SemanticColors.of(context).primary,
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// Rewrite the field with grouped digits, keeping the caret at the end.
/// Invalid input is left exactly as typed so the validator can flag it,
/// instead of being silently rewritten to 0.
void _groupAmount(TextEditingController controller, int decimals) {
  final parsed = tryParseAmount(controller.text);
  if (parsed == null) return;
  final s = groupedNumber(parsed, decimals: decimals);
  controller.value = TextEditingValue(
    text: s,
    selection: TextSelection.collapsed(offset: s.length),
  );
}

/// ---------------- Jalali date field ----------------
class JalaliDateField extends StatelessWidget {
  const JalaliDateField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.icon = Icons.calendar_month_rounded,
    this.helper,
  });

  final String label;
  final DateTime value;
  final ValueChanged<DateTime> onChanged;
  final IconData icon;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        final res = await showJalaliPicker(context, initial: value);
        if (res != null) onChanged(res);
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label.tr,
          prefixIcon: Icon(icon, size: 19),
          helperText: helper?.tr,
        ),
        child: Text(
          J.dFull(value),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: FontSizes.body,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// ---------------- Generic selection field ----------------
class SelectField<T> extends StatelessWidget {
  const SelectField({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.labelOf,
    required this.onChanged,
    this.subOf,
    this.iconOf,
    this.icon,
    this.placeholder = 'Select',
    this.clearable = false,
    this.searchHint = 'Search...',
    this.sheetTitle,
    this.extraActionLabel,
    this.onExtraAction,
    this.validator,
    this.isChild,
  });

  final String label;
  final T? value;
  final List<T> items;
  final String Function(T) labelOf;
  final String Function(T)? subOf;
  final IconData Function(T)? iconOf;
  final IconData? icon;
  final ValueChanged<T?> onChanged;
  final String placeholder;
  final bool clearable;
  final String searchHint;
  final String? sheetTitle;
  final String? extraActionLabel;
  final VoidCallback? onExtraAction;
  final String? Function(T?)? validator;

  /// When provided, matching items render indented in the pick sheet
  /// (one level of nesting, e.g. subcategories under their category).
  final bool Function(T)? isChild;

  @override
  Widget build(BuildContext context) {
    final hasValue = value != null;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () async {
        final res = await showPickSheet<T>(
          context,
          title: sheetTitle ?? label,
          items: items,
          current: value,
          labelOf: labelOf,
          subOf: subOf,
          iconOf: iconOf,
          clearable: clearable,
          searchHint: searchHint,
          extraActionLabel: extraActionLabel,
          isChild: isChild,
        );
        if (res == null) return;
        if (res.cleared) {
          onChanged(null);
        } else if (res.extra) {
          onExtraAction?.call();
        } else {
          onChanged(res.value);
        }
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label.tr,
          prefixIcon: icon == null ? null : Icon(icon, size: 19),
          errorText: validator != null ? validator!(value)?.tr : null,
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          transitionBuilder: (child, animation) {
            return SlideTransition(
              position:
                  Tween<Offset>(
                    begin: const Offset(0.1, 0),
                    end: Offset.zero,
                  ).animate(
                    CurvedAnimation(
                      parent: animation,
                      curve: Curves.easeOutCubic,
                    ),
                  ),
              child: FadeTransition(opacity: animation, child: child),
            );
          },
          child: Text(
            key: ValueKey(hasValue ? labelOf(value as T).tr : placeholder.tr),
            hasValue ? labelOf(value as T).tr : placeholder.tr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: FontSizes.body,
              fontWeight: hasValue ? FontWeight.w600 : FontWeight.w400,
              color: hasValue ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The result of the shared pick sheet: a chosen item, an explicit "none"
/// (clearable fields), or a request for the sheet's extra action.
class PickResult<T> {
  final T? value;
  final bool cleared;
  final bool extra;
  const PickResult(this.value, {this.cleared = false, this.extra = false});
}

/// Opens the shared selection sheet and returns what the user picked.
///
/// [SelectField] uses it internally, and forms that offer a compact chip row
/// (top customers, categories) reuse it behind a "see all" chip, so the sheet
/// stays one widget with one behavior everywhere.
Future<PickResult<T>?> showPickSheet<T>(
  BuildContext context, {
  required String title,
  required List<T> items,
  required T? current,
  required String Function(T) labelOf,
  String Function(T)? subOf,
  IconData Function(T)? iconOf,
  bool clearable = false,
  String searchHint = 'Search...',
  String? extraActionLabel,
  bool Function(T)? isChild,
}) {
  return showLedgerSheet<PickResult<T>>(
    context,
    builder: (_) => _PickSheet<T>(
      title: title,
      items: items,
      current: current,
      labelOf: labelOf,
      isChild: isChild,
      subOf: subOf,
      iconOf: iconOf,
      clearable: clearable,
      searchHint: searchHint,
      extraActionLabel: extraActionLabel,
    ),
  );
}

class _PickSheet<T> extends StatefulWidget {
  const _PickSheet({
    required this.title,
    required this.items,
    required this.current,
    required this.labelOf,
    this.subOf,
    this.iconOf,
    this.clearable = false,
    this.searchHint = 'Search...',
    this.extraActionLabel,
    this.isChild,
  });

  final String title;
  final List<T> items;
  final T? current;
  final String Function(T) labelOf;
  final String Function(T)? subOf;
  final IconData Function(T)? iconOf;
  final bool clearable;
  final String searchHint;
  final String? extraActionLabel;

  /// When provided, items for which it returns true render indented
  /// (one level of nesting, e.g. subcategories under their category).
  final bool Function(T)? isChild;

  @override
  State<_PickSheet<T>> createState() => _PickSheetState<T>();
}

class _PickSheetState<T> extends State<_PickSheet<T>> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isChild = widget.isChild;
    final items = widget.items
        .where(
          (e) =>
              _q.isEmpty ||
              widget.labelOf(e).tr.toLowerCase().contains(_q.toLowerCase()),
        )
        .toList();

    return DraggableScrollableSheet(
      initialChildSize: 0.62,
      maxChildSize: 0.92,
      minChildSize: 0.35,
      // The sheet's surface is a Material (not a decorated Container):
      // ListTiles with a tap handler assert that no colored DecoratedBox
      // sits between them and their nearest Material ancestor.
      builder: (ctx, controller) => Material(
        color: theme.cardColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
        child: Column(
          children: [
            const SizedBox(height: 10),
            SheetHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title.tr,
                      style: const TextStyle(
                        fontSize: FontSizes.title,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close'.tr,
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            if (widget.items.length > 7)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: widget.searchHint.tr,
                    prefixIcon: const Icon(Icons.search_rounded, size: 19),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _q = v.trim()),
                ),
              ),
            Expanded(
              child: items.isEmpty &&
                      !widget.clearable &&
                      widget.extraActionLabel == null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          (_q.isEmpty ? 'Nothing to select' : 'No results').tr,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: FontSizes.body,
                            color: SemanticColors.of(context).muted,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                controller: controller,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount:
                    items.length +
                    (widget.clearable ? 1 : 0) +
                    (widget.extraActionLabel != null ? 1 : 0),
                itemBuilder: (context, index) {
                  var itemIndex = index;
                  if (widget.clearable) {
                    if (index == 0) {
                      return ListTile(
                        leading: const Icon(Icons.block_rounded, size: 20),
                        title: Text('None'.tr),
                        onTap: () => Navigator.pop(
                          context,
                          const PickResult(null, cleared: true),
                        ),
                      );
                    }
                    itemIndex--;
                  }
                  if (itemIndex >= items.length) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                      child: FilledButton.tonalIcon(
                        onPressed: () => Navigator.pop(
                          context,
                          const PickResult(null, extra: true),
                        ),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: Text(widget.extraActionLabel!.tr),
                      ),
                    );
                  }
                  final item = items[itemIndex];
                  return ListTile(
                    leading: widget.iconOf == null
                        ? null
                        : Icon(widget.iconOf!(item), size: 20),
                    title: isChild != null && isChild(item)
                        ? Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: 24,
                            ),
                            child: Text(
                              widget.labelOf(item).tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          )
                        : Text(
                            widget.labelOf(item).tr,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    subtitle: widget.subOf == null
                        ? null
                        : Text(
                            widget.subOf!(item),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: widget.current == item
                        ? Icon(
                            Icons.check_circle_rounded,
                            size: 20,
                            color: SemanticColors.of(context).primary,
                          )
                        : null,
                    onTap: () => Navigator.pop(context, PickResult(item)),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ---------------- Plain text field ----------------
class AppTextField extends StatelessWidget {
  const AppTextField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.suffix,
    this.icon,
    this.maxLines = 1,
    this.keyboardType,
    this.validator,
    this.textInputAction,
    this.onChanged,
    this.textCapitalization = TextCapitalization.none,
    this.minLines,
    this.textDirection,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;

  /// Short unit shown at the field's end (e.g. GB), so the label
  /// itself can stay short and never truncates.
  final String? suffix;
  final IconData? icon;
  final int maxLines;
  final TextInputType? keyboardType;
  final String? Function(String?)? validator;

  /// Keyboard action button; single-line fields default to "next" so tabbing
  /// through a form never requires tapping the screen. Pass
  /// [TextInputAction.done] on the last field of a form.
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final TextCapitalization textCapitalization;
  final int? minLines;

  /// Phone numbers and usernames read left-to-right even in RTL.
  final TextDirection? textDirection;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      minLines: minLines,
      textCapitalization: textCapitalization,
      textDirection: textDirection,
      onChanged: onChanged,
      keyboardType: keyboardType,
      textInputAction:
          textInputAction ?? (maxLines == 1 ? TextInputAction.next : null),
      decoration: InputDecoration(
        // Auto-shrink instead of ellipsizing: a long label in a
        // half-width field («حجم مصرف‌شده») must stay readable.
        label: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(label.tr, maxLines: 1, softWrap: false),
        ),
        hintText: hint?.tr,
        suffixText: suffix?.tr,
        prefixIcon: icon == null ? null : Icon(icon, size: 19),
      ),
      validator: (value) => validator?.call(value)?.tr,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
    );
  }
}

/// ---------------- Confirmation dialog ----------------
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String okLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool danger = false,
}) async {
  final res = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title.tr),
      content: Text(message.tr, style: const TextStyle(height: 1.7)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(cancelLabel.tr),
        ),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(
                  backgroundColor: SemanticColors.of(context).dangerFill,
                  foregroundColor: Colors.white,
                )
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(okLabel.tr),
        ),
      ],
    ),
  );
  return res ?? false;
}

/// How long a message stays on screen.
///
/// Material's own default is four seconds. The app used two, which is not
/// enough to read a Persian sentence: the bar was gone before the eye had
/// finished the first line, and a message like "this category is already a
/// quick button" was gone before it had been read at all.
const Duration kSnackDuration = Duration(seconds: 4);

/// Errors stay up longer than confirmations. They carry information the user
/// has to act on, and they are the messages people want to read twice.
const Duration kSnackErrorDuration = Duration(seconds: 6);

/// A message with an action ("Undo") keeps Material's own window: long enough
/// to notice the button, short enough not to sit over the next screen.
const Duration kSnackActionDuration = Duration(seconds: 5);

void showSnack(
  BuildContext context,
  String message, {
  bool error = false,
  String? actionLabel,
  VoidCallback? onAction,
  Duration? duration,
}) {
  showMessengerSnack(
    ScaffoldMessenger.of(context),
    message,
    error: error,
    actionLabel: actionLabel,
    onAction: onAction,
    duration: duration,
  );
}

/// Same as [showSnack], but for callers that already hold the messenger.
///
/// Saving flows resolve the messenger *before* their `await` and then use this
/// function afterwards, so no `BuildContext` is read once the async work has
/// started (see `use_build_context_synchronously`).
///
/// Every message in the app goes through here, so this is where the feedback
/// contract lives:
///
///  * **A status icon.** A tick and a warning sign read at a glance, and
///    they carry the meaning without relying on the background colour alone —
///    which matters for colour-blind users and for anyone looking at a
///    washed-out screen in daylight.
///  * **A contrast-safe surface.** The text colour is computed from the bar's
///    own background instead of being left to the theme's inverse pair, so a
///    dark bar can never end up with dark text on it — the old theme left the
///    colour unset, and the bar relied on a default it never checked.
///  * **Enough time to read.** Four seconds for a confirmation, six for an
///    error, five when there is an action to press.
void showMessengerSnack(
  ScaffoldMessengerState messenger,
  String message, {
  bool error = false,
  String? actionLabel,
  VoidCallback? onAction,
  Duration? duration,
  IconData? icon,
}) {
  final theme = Theme.of(messenger.context);
  final normal =
      theme.snackBarTheme.backgroundColor ?? theme.colorScheme.inverseSurface;
  final background = error
      ? SemanticColors.of(messenger.context).dangerFill
      : normal;
  // Dark surface, light text — computed, never assumed, so a future theme
  // change cannot flip the message into an unreadable one.
  final foreground =
      ThemeData.estimateBrightnessForColor(background) == Brightness.dark
      ? Colors.white
      : theme.colorScheme.onSurface;
  final glyph =
      icon ?? (error ? Icons.error_outline_rounded : Icons.check_rounded);

  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        backgroundColor: background,
        duration:
            duration ??
            (actionLabel != null
                ? kSnackActionDuration
                : error
                ? kSnackErrorDuration
                : kSnackDuration),
        content: Row(
          children: [
            Icon(glyph, size: 19, color: foreground),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message.tr,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w600,
                  color: foreground,
                ),
              ),
            ),
          ],
        ),
        action: actionLabel == null
            ? null
            : SnackBarAction(
                label: actionLabel.tr,
                textColor: foreground,
                onPressed: () => onAction?.call(),
              ),
      ),
    );
}

/// A row formatted as “label: value”.
class InfoRow extends StatelessWidget {
  const InfoRow(
    this.label,
    this.value, {
    super.key,
    this.valueColor,
    this.icon,
  });

  final String label;
  final Widget value;
  final Color? valueColor;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: SemanticColors.of(context).muted),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                label.tr,
                softWrap: false,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: onSurface.withValues(alpha: 0.7),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: valueColor,
                ),
                child: value,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Transaction row shared across pages
class TxnTile extends StatelessWidget {
  const TxnTile({
    super.key,
    required this.txn,
    required this.categoryName,
    this.customerName,
    this.onTap,
    this.showCustomer = true,
    this.showDate = true,
    this.compactSubtitle = false,
  });

  final Txn txn;
  final String categoryName;
  final String? customerName;
  final VoidCallback? onTap;
  final bool showCustomer;

  /// False on the transactions page, where the day group header
  /// already carries the date — repeating it in every row is noise.
  final bool showDate;

  /// One auto-shrinking subtitle line instead of wrapping.
  final bool compactSubtitle;

  Color _colorOf(BuildContext context) =>
      txn.kind.colorIn(SemanticColors.of(context));

  @override
  Widget build(BuildContext context) {
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;
    final compactAmounts = MediaQuery.sizeOf(context).width < 360;
    final hasNote = txn.note.trim().isNotEmpty;
    // Stored notes from older builds carry English prefixes
    // («Sale: ۲ ماهه…»); translate the known generated prefixes at
    // display time so they never leak into the Persian UI. User-typed
    // notes pass through untouched.
    String displayNote(String raw) {
      // Adjustment notes are stored as the English key plus the user's
      // optional words («Balance adjustment: اشتباه ثبت شده بود»).
      const adjustmentPrefix = 'Balance adjustment';
      if (raw == adjustmentPrefix) return adjustmentPrefix.tr;
      if (raw.startsWith('$adjustmentPrefix: ')) {
        return '${adjustmentPrefix.tr}: '
            '${raw.substring(adjustmentPrefix.length + 2)}';
      }
      // Generated prefixes repeat the row title («تمدید اشتراک» +
      // «تمدید: ۲ ماهه…»); keep only the plan part.
      for (final prefix in [
        'Sale: ',
        'Renewal: ',
        'Payment for ',
        'فروش: ',
        'تمدید: ',
        'پرداخت برای ',
      ]) {
        if (raw.startsWith(prefix)) {
          return raw.substring(prefix.length).tr;
        }
      }
      return raw.tr;
    }

    final noteText = hasNote ? displayNote(txn.note.trim()) : '';
    // Collapse repeated path segments («سوپرمارکت › سوپرمارکت» → one name)
    // wherever the category label came from.
    final catParts = categoryName
        .split('›')
        .map((e) => e.trim().tr)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    // «تمدید اشتراک › تمدید» repeats itself: drop a segment that is
    // already contained in another segment of the same path.
    catParts.removeWhere(
      (part) => catParts.any(
        (other) =>
            other != part &&
            other.toLowerCase().contains(part.toLowerCase()),
      ),
    );
    final catText = catParts.join(' › ');
    final isAdjustment = txn.kind == TxnKind.adjustment;
    // A correction has no category; naming the row after the kind
    // («اصلاح مانده») instead of «بدون دسته‌بندی» says what it is, and
    // the user's note rides in the subtitle below.
    final title = isAdjustment
        ? 'Balance adjustment'.tr
        : catText.isNotEmpty
        ? catText
        : (hasNote ? noteText : '—');
    final hasTime = txn.date.hour != 0 || txn.date.minute != 0;
    // Personal rows have no customer concept, and «No customer» is noise
    // everywhere; cash/credit and the note ride in the same subtitle line
    // so a row is title + one info line, never three stacked lines.
    final showCust =
        showCustomer &&
        txn.scope != TxnScope.personal &&
        customerName != null &&
        customerName != 'No customer'.tr;
    // Date/customer first, note last: the note is the part that may
    // ellipsize, never the date or who it was for.
    final sub = <String>[
      if (showDate) J.d(txn.date),
      if (hasTime) Fmt.clock(txn.date),
      if (showCust) customerName!,
      // Direction in words, so the signed amount is never the only
      // clue which way the debt moved.
      if (isAdjustment)
        (txn.credit ? 'Debt increased' : 'Debt decreased').tr,
      if (hasNote && noteText != title) noteText,
      // Credit sales carry the «اعتباری» chip by the title instead.
      if (txn.kind.isProfitKind && !(txn.kind == TxnKind.income && txn.credit))
        (txn.credit ? 'Credit'.tr : 'Cash'.tr),
      if (txn.kind == TxnKind.refund)
        (txn.credit ? 'Debt cancellation' : 'Cash refund').tr,
    ].join(' • ');

    // Signed amount: money in positive, money out negative. An
    // adjustment signs by debt direction instead — debt up positive,
    // debt down negative — matching Ledger.balanceEffect.
    final signedAmount =
        txn.amount *
        switch (txn.kind) {
          TxnKind.income || TxnKind.receive => 1,
          TxnKind.expense ||
          TxnKind.refund ||
          TxnKind.payablePayment => -1,
          TxnKind.adjustment => txn.credit ? 1 : -1,
        };

    // A credit sale is not cash in the box: muted colour, outline
    // icon and an «اعتباری» chip, so it never reads like a payment.
    final isCreditSale = txn.kind == TxnKind.income && txn.credit;
    final rowColor = isCreditSale
        ? SemanticColors.of(context).muted
        : _colorOf(context);
    return ListTile(
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: rowColor.withValues(alpha: isCreditSale ? 0.08 : 0.12),
          borderRadius: BorderRadius.circular(11),
          border: isCreditSale
              ? Border.all(color: rowColor.withValues(alpha: 0.45))
              : null,
        ),
        child: Icon(
          isCreditSale ? Icons.receipt_long_outlined : txn.kind.icon,
          size: 17,
          color: rowColor,
        ),
      ),
      // The whole title+chip unit scales down together: shrinking only
      // the title still overflowed at narrow width + large text,
      // because the fixed «اعتباری» chip plus its spacing alone are
      // wider than the 93px the title slot can shrink to. One
      // FittedBox around both guarantees no overflow at any width.
      title: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 1,
              softWrap: false,
              style: const TextStyle(
                fontSize: FontSizes.body,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (isCreditSale) ...[
              const SizedBox(width: Insets.sm),
              TagChip(
                'Credit',
                key: const ValueKey('txn_credit_chip'),
                color: rowColor,
                dense: true,
              ),
            ],
          ],
        ),
      ),
      // Full subtitle, wrapping instead of ellipsizing: the date and
      // note were cut («تا ۱۴۰...») on the customer page. The
      // transactions page asks for one auto-shrinking line instead.
      subtitle: compactSubtitle
          ? FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                sub,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  color: onSurfaceVariant,
                ),
              ),
            )
          : Text(
              sub,
              style: TextStyle(
                fontSize: FontSizes.caption,
                color: onSurfaceVariant,
              ),
            ),
      trailing: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: compactAmounts ? 104 : 136),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            // CopyMoney receives the signed value so long-pressing an
            // expense copies a negative number — matching what the eye sees
            // and what spreadsheets expect.
            CopyMoney(
              value: signedAmount,
              child: Text(
                Money.text(
                  signedAmount,
                  currency: txn.currency,
                  signed: false,
                  compact: compactAmounts,
                ),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: rowColor,
                ),
              ),
            ),
            if (txn.rateToBase != 1)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  Money.text(
                    txn.amount * txn.rateToBase,
                    withSymbol: false,
                    compact: compactAmounts,
                  ),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    color: onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// ---------------- Collapsible section ----------------
/// A card whose header (title, optional summary, and chevron) is always
/// visible while the body expands on tap.
///
/// Used for reference content such as charts: the section stays one glance
/// away, but the page does not have to carry it at full height all the time.
/// The header summary is a good place for the key number, so collapsing never
/// hides the headline figure.
class CollapsibleCard extends StatefulWidget {
  const CollapsibleCard({
    super.key,
    required this.title,
    required this.child,
    this.icon,
    this.summary,
    this.bodyPadding = const EdgeInsets.fromLTRB(14, 0, 14, 14),
    this.headerPadding = const EdgeInsets.fromLTRB(14, 12, 12, 12),
    this.initiallyExpanded = false,
    this.embedded = false,
  });

  final String title;
  final Widget child;
  final IconData? icon;

  /// Key figure shown in the header, always visible.
  final Widget? summary;
  final EdgeInsets bodyPadding;

  /// Header padding; dashboard rows pass a tighter value so a collapsed
  /// section is one compact 48dp row, not a tall card.
  final EdgeInsets headerPadding;
  final bool initiallyExpanded;

  /// Render without the outer Card, for stacking several collapsible
  /// rows inside one shared card (dashboard budget + trend).
  final bool embedded;

  @override
  State<CollapsibleCard> createState() => _CollapsibleCardState();
}

class _CollapsibleCardState extends State<CollapsibleCard> {
  late bool _expanded = widget.initiallyExpanded;

  void _toggle() {
    Haptics.selection();
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: InkWell(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(Radii.card),
              ),
              onTap: _toggle,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: Taps.minHeight),
                child: Padding(
                  padding: widget.headerPadding,
                  child: Row(
                  children: [
                    if (widget.icon != null) ...[
                      Icon(
                        widget.icon,
                        size: 17,
                        color: SemanticColors.of(context).muted,
                      ),
                      const SizedBox(width: Insets.sm),
                    ],
                    Expanded(
                      child: Text(
                        widget.title.tr,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: FontSizes.body,
                          fontWeight: FontWeight.w700,
                          color: onSurface.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                    if (widget.summary != null) ...[
                      Flexible(
                        fit: FlexFit.loose,
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerEnd,
                            child: widget.summary!,
                          ),
                        ),
                      ),
                      const SizedBox(width: Insets.xs),
                    ],
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: Motion.adaptive(context, Motion.expand),
                      child: Icon(
                        Icons.expand_more_rounded,
                        size: 20,
                        color: SemanticColors.of(context).muted,
                      ),
                    ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.adaptive(context, Motion.expand),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: _expanded
                ? Padding(padding: widget.bodyPadding, child: widget.child)
                : const SizedBox(width: double.infinity),
          ),
        ],
      );
    return widget.embedded ? content : Card(child: content);
  }
}

/// ---------------- Filter toggle ----------------
/// Square button that opens the filter panel. A count badge shows how many
/// filters are active, and the icon highlights while the panel is open, so the
/// current filter state stays visible even though the chips are tucked away.
class FilterToggleButton extends StatelessWidget {
  const FilterToggleButton({
    super.key,
    required this.activeCount,
    required this.expanded,
    required this.onPressed,
  });

  final int activeCount;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final highlighted = expanded || activeCount > 0;
    return Semantics(
      button: true,
      label: 'Filters'.tr,
      value: activeCount == 0
          ? null
          : 'Active filters: {count}'.trArgs({'count': activeCount}),
      expanded: expanded,
      onTap: () {
        Haptics.tap();
        onPressed();
      },
      child: ExcludeSemantics(
        child: Tooltip(
          message: 'Filters'.tr,
          child: Material(
            color: highlighted
                ? SemanticColors.of(context).primary.withValues(alpha: 0.12)
                : Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(Radii.field),
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.field),
              onTap: () {
                Haptics.tap();
                onPressed();
              },
              child: Container(
                width: 52,
                height: 56,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Radii.field),
                  border: Border.all(
                    color: highlighted
                        ? SemanticColors.of(context).primary.withValues(alpha: 0.5)
                        : Theme.of(context).dividerColor,
                  ),
                ),
                child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Icon sits low so the count badge in the top
                      // corner never overlaps the sliders.
                      Transform.translate(
                        offset: Offset(0, activeCount > 0 ? 6 : 0),
                        child: Icon(
                          Icons.tune_rounded,
                          size: 20,
                          color: highlighted ? SemanticColors.of(context).primary : null,
                        ),
                      ),
                      if (activeCount > 0)
                        PositionedDirectional(
                          top: 3,
                          end: 3,
                          child: Container(
                            key: const ValueKey('filter_count_badge'),
                            constraints: const BoxConstraints(
                              minWidth: 16,
                              minHeight: 16,
                            ),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              Fmt.number(activeCount),
                              style: TextStyle(
                                fontSize: FontSizes.caption,
                                fontWeight: FontWeight.w700,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
  }

  /// Removable chip describing one active filter; tapping it clears that filter.
  class FilterPill extends StatelessWidget {
    const FilterPill({
      super.key,
      required this.label,
      required this.onClear,
      this.icon,
    });

    final String label;
    final VoidCallback onClear;
    final IconData? icon;

    @override
    Widget build(BuildContext context) {
      return AppChip(
        label: Text(label),
        icon: icon,
        selected: true,
        semanticLabel: 'Clear filter: {filter}'.trArgs({'filter': label}),
        trailing: Icon(Icons.close_rounded, size: 16, color: SemanticColors.of(context).primary),
        onTap: onClear,
      );
    }
  }

  /// ---------------- Swipe hint ----------------
  /// Revealed behind a row while it is being swiped: the icon and the name of the
  /// action the swipe will perform.
  ///
  /// A gesture has nothing to tap, so the hint is what makes it discoverable and
  /// what tells the two directions apart. The action itself is confirmed by the
  /// row snapping back (the row is never dismissed), so nothing disappears from
  /// the list.
  class SwipeHint extends StatelessWidget {
    const SwipeHint({
      super.key,
      required this.icon,
      required this.label,
      required this.color,
      required this.alignment,
      this.borderRadius,
    });

    final IconData icon;
    final String label;
    final Color color;

    /// Where the hint sits: the leading edge for a right swipe, the trailing edge
    /// for a left swipe.
    final AlignmentGeometry alignment;
    final BorderRadius? borderRadius;

    @override
    Widget build(BuildContext context) {
      return Container(
        alignment: alignment,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: borderRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: Insets.sm),
            Flexible(
              child: Text(
                label.tr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      );
    }
  }

  /// Runs [action] on the frame after a swipe has been let go, so a swiped row
  /// is already on its way home before anything opens over it.
  ///
  /// `Dismissible` slides its row a full row-width off-screen *before* it calls
  /// `confirmDismiss`, and it leaves the row there until that future resolves.
  /// Awaiting a sheet or a page inside the callback therefore parks the row off
  /// screen for the whole time the sheet is open — visible as a coloured gap in
  /// the list through the sheet's translucent barrier. Returning `false`
  /// straight away and opening on the next frame lets the row spring home and
  /// the sheet rise at the same time.
  ///
  /// Use it like this:
  ///
  /// ```dart
  /// confirmDismiss: (direction) {
  ///   afterSwipeSnapBack(context, () => showPaymentSheet(context, ...));
  ///   return Future.value(false);
  /// },
  /// ```
  void afterSwipeSnapBack(BuildContext context, Future<void> Function() action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      action();
    });
  }

  /// ---------------- Status dot ----------------
  /// Tiny colored dot for a status that would otherwise need a full chip.
  ///
  /// The label is not dropped: screen readers announce it and long-pressing the
  /// dot shows it as a tooltip.
  class StatusDot extends StatelessWidget {
    const StatusDot({
      super.key,
      required this.color,
      required this.label,
      this.size = 8,
    });

    final Color color;
    final String label;
    final double size;

    @override
    Widget build(BuildContext context) {
      return Semantics(
        label: label.tr,
        child: Tooltip(
          message: label.tr,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ),
      );
    }
  }

  /// The dashed rule of a ledger page drawing itself under the empty-state
  /// icon; a small dot rides the tip like a pen while it is still moving.
  class _DashLinePainter extends CustomPainter {
    _DashLinePainter({required this.t, required this.line, required this.tip});

    final double t;
    final Color line;
    final Color tip;

    @override
    void paint(Canvas canvas, Size size) {
      if (t <= 0) return;
      const dash = 9.0;
      const gap = 6.5;
      final y = size.height / 2 + 2;
      final total = size.width * t;
      final paint = Paint()
        ..color = line
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round;
      var x = 0.0;
      while (x < total) {
        final end = x + dash > total ? total : x + dash;
        if (end > x) canvas.drawLine(Offset(x, y), Offset(end, y), paint);
        x += dash + gap;
      }
      if (t < 1) {
        canvas.drawCircle(Offset(total, y), 2.4, Paint()..color = tip);
      }
    }

    @override
    bool shouldRepaint(_DashLinePainter old) =>
        old.t != t || old.line != line || old.tip != tip;
  }

  /// The little grab handle at the top of every bottom sheet.
  ///
  /// One shared widget instead of ten hand-rolled containers: always
  /// centered, always 44x4 with soft corners — in every sheet of the app
  /// (ledger, payment, quick record, SMS review, pickers...). `Align` keeps
  /// it centered even inside `CrossAxisAlignment.stretch` columns, which is
  /// where the old handles used to stretch to the full sheet width.
  class SheetHandle extends StatelessWidget {
    const SheetHandle({super.key});

    @override
    Widget build(BuildContext context) {
      return Align(
        alignment: Alignment.topCenter,
        child: Container(
          width: 44,
          height: 4,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      );
    }
  }

  /// ---------------- Copy on long-press ----------------
  /// Long-press any money amount to copy the plain number to the clipboard.
  ///
  /// Feedback: a haptic tick, the number pops, and a small "Copied" chip
  /// floats up and fades. No dialogs, no menus — the fastest possible path
  /// from "I see this number" to "it is in the clipboard".
  class CopyMoney extends StatefulWidget {
    const CopyMoney({super.key, required this.value, required this.child});

    final double value;
    final Widget child;

    @override
    State<CopyMoney> createState() => _CopyMoneyState();
  }

  class _CopyMoneyState extends State<CopyMoney> {
    bool _pop = false;

    Future<void> _copy() async {
      Haptics.tap();
      await Clipboard.setData(
        ClipboardData(text: widget.value.round().toString()),
      );
      if (!mounted) return;
      setState(() => _pop = true);
      Future.delayed(const Duration(milliseconds: 240), () {
        if (mounted) setState(() => _pop = false);
      });
      _showChip();
    }

    void _showChip() {
      if (!Motion.motionEnabled) return;
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      final box = context.findRenderObject();
      if (overlay == null || box is! RenderBox || !box.hasSize) return;
      final at = box.localToGlobal(box.size.center(Offset.zero));
      late final OverlayEntry entry;
      entry = OverlayEntry(
        builder: (_) => _CopyChip(
          at: at,
          onDone: () {
            if (entry.mounted) entry.remove();
          },
        ),
      );
      overlay.insert(entry);
    }

    @override
    Widget build(BuildContext context) {
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: _copy,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 1, end: _pop ? 1.10 : 1),
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          builder: (context, scale, child) =>
              Transform.scale(scale: scale, child: child),
          child: widget.child,
        ),
      );
    }
  }

  class _CopyChip extends StatefulWidget {
    const _CopyChip({required this.at, required this.onDone});

    final Offset at;
    final VoidCallback onDone;

    @override
    State<_CopyChip> createState() => _CopyChipState();
  }

  class _CopyChipState extends State<_CopyChip>
      with SingleTickerProviderStateMixin {
    late final AnimationController _c =
        AnimationController(
            vsync: this,
            duration: const Duration(milliseconds: 950),
          )
          ..addListener(() {
            if (_c.isCompleted) widget.onDone();
          })
          ..forward();

    @override
    void dispose() {
      _c.dispose();
      super.dispose();
    }

    @override
    Widget build(BuildContext context) {
      final scheme = Theme.of(context).colorScheme;
      return IgnorePointer(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, child) {
            final t = _c.value;
            final appear = Curves.easeOutBack.transform(
              (t / 0.22).clamp(0.0, 1.0),
            );
            final fade = t < 0.72 ? 1.0 : 1 - ((t - 0.72) / 0.28).clamp(0.0, 1.0);
            final rise = 30 * Curves.easeOutCubic.transform(t);
            return Opacity(
              opacity: fade,
              child: Transform.translate(
                offset: Offset(widget.at.dx - 46, widget.at.dy - 52 - rise),
                child: Transform.scale(scale: appear, child: child),
            ),
          );
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.inverseSurface,
            borderRadius: BorderRadius.circular(11),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.check_rounded,
                  size: 14,
                  color: scheme.inversePrimary,
                ),
                const SizedBox(width: 5),
                Text(
                  'Copied'.tr,
                  style: TextStyle(
                    fontSize: FontSizes.caption,
                    fontWeight: FontWeight.w700,
                    color: scheme.onInverseSurface,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// ---------------- Swipe row actions ----------------
/// One row action revealed by a trailing swipe.
class SwipeAction {
  const SwipeAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;

  /// Localization key, translated at render time.
  final String label;
  final Color color;
  final VoidCallback onTap;
}

/// Swipe a row toward its trailing edge to fan open a panel of actions.
///
/// Direction-aware (RTL mirrors everything), rubber-bands past full open,
/// snaps open or shut on fling, ticks once when the release threshold is
/// crossed, and each button scales in with a small stagger. Tapping the row
/// while open closes the panel instead of activating the row.
class SwipeActions extends StatefulWidget {
  const SwipeActions({
    super.key,
    required this.child,
    required this.actions,
    this.panelWidth = defaultPanelWidth,
  });

  /// Three actions at 56dp each: enough for a 34dp circle and a label that
  /// is still legible at 10.5, with room for a finger to land on the right
  /// one. At the old 150 the labels were set at 9.5 and squeezed.
  static const double defaultPanelWidth = 168;

  final Widget child;
  final List<SwipeAction> actions;
  final double panelWidth;

  @override
  State<SwipeActions> createState() => _SwipeActionsState();
}

class _SwipeActionsState extends State<SwipeActions>
    with SingleTickerProviderStateMixin {
  /// A flick decides on its own, in either direction.
  static const double _flingVelocity = 600;

  double _open = 0;
  double _snapFrom = 0;
  double _snapTarget = 0;
  bool _ticked = false;
  bool _watchingOutside = false;
  late final AnimationController _snap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );

  @override
  void dispose() {
    _watchOutside(false);
    _snap.dispose();
    super.dispose();
  }

  double get _current => _snap.isAnimating
      ? _snapFrom +
            (_snapTarget - _snapFrom) *
                Curves.easeOutCubic.transform(_snap.value)
      : _open;

  /// Reads the animated value *before* the spring is stopped. `_open` holds the
  /// target, so re-grabbing a row that is still settling would otherwise
  /// teleport it to where it was heading.
  double _adopt() {
    final now = _current;
    _snap.stop();
    return now;
  }

  void _animateTo(double target) {
    final from = _current;
    // Watching for outside touches is also what keeps two rows from being open
    // at once: the pointer-down that starts a swipe on another row lands
    // outside this one and closes it first.
    _watchOutside(target > 0);
    // Nothing to animate. Starting the controller anyway would rebuild the row
    // for 200 ms and keep `pumpAndSettle` busy for no reason.
    if (from == target && !_snap.isAnimating && _open == target) return;
    // `_open` is read by the PopScope above and by the buttons' `enabled`, and
    // neither of them sits under the AnimatedBuilder that rebuilds on every
    // tick. Without setState the row would close visually while `canPop` stayed
    // false — and the page could then never be popped again.
    setState(() {
      _snapFrom = from;
      _snapTarget = target;
      _open = target;
    });
    _snap.forward(from: 0);
  }

  void _watchOutside(bool on) {
    if (on == _watchingOutside) return;
    _watchingOutside = on;
    final router = WidgetsBinding.instance.pointerRouter;
    if (on) {
      router.addGlobalRoute(_onGlobalPointerDown);
    } else {
      router.removeGlobalRoute(_onGlobalPointerDown);
    }
  }

  /// Closes the row when anything else in the app is touched — another row, the
  /// list behind it, the navigation bar. Without this an opened row stayed open
  /// until it was touched again, and several rows could be open at once.
  void _onGlobalPointerDown(PointerEvent e) {
    if (e is! PointerDownEvent || !mounted) return;
    final box = context.findRenderObject();
    if (box is RenderBox &&
        box.hasSize &&
        box.paintBounds.contains(box.globalToLocal(e.position))) {
      // Inside this row: tapping its content already closes it, and the action
      // buttons must stay tappable, so this pointer is the row's own business.
      return;
    }
    _animateTo(0);
  }

  double _sign(BuildContext context) =>
      Directionality.of(context) == TextDirection.rtl ? 1 : -1;

  void _onUpdate(DragUpdateDetails d) {
    final now = _adopt();
    final delta = (d.delta.dx * _sign(context)) / widget.panelWidth;
    setState(() => _open = (now + delta).clamp(-0.02, 1.25));
    if (!_ticked && _open >= 0.5) {
      _ticked = true;
      Haptics.selection();
    } else if (_ticked && _open < 0.45) {
      _ticked = false;
    }
  }

  void _onEnd(DragEndDetails d) {
    final v = (d.primaryVelocity ?? 0) * _sign(context);
    if (v < -_flingVelocity) {
      // Flicking an open row shut has to close it, even though the drag had not
      // travelled back past the halfway point yet — the old check re-opened it.
      _animateTo(0);
    } else if (_open > 0.5 || v > _flingVelocity) {
      _animateTo(1);
    } else {
      _animateTo(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.actions.isEmpty) return widget.child;
    // An open row is a mode of its own, so the system back button — and
    // Android's predictive back — folds the row instead of leaving the page.
    // Touching anywhere else already closes it, which is also what keeps a
    // single row open at a time, so at most one row ever refuses to pop.
    //
    // The scope stays in the tree whether or not it refuses: swapping it in
    // and out would remount the row underneath and replay its enter motion.
    return PopScope(
      canPop: _open < 0.99,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _animateTo(0);
      },
      // A swipe is invisible to a screen reader: the same actions ride on
      // the row as custom semantics actions (TalkBack's actions menu), so
      // edit/duplicate/delete never require the gesture.
      child: Semantics(
        customSemanticsActions: {
          for (final action in widget.actions)
            CustomSemanticsAction(label: action.label.tr): action.onTap,
        },
        child: _row(context),
      ),
    );
  }

  Widget _row(BuildContext context) {
    return GestureDetector(
      onHorizontalDragUpdate: _onUpdate,
      onHorizontalDragEnd: _onEnd,
      onHorizontalDragCancel: () => _animateTo(0),
      child: AnimatedBuilder(
        animation: _snap,
        builder: (context, child) {
          final raw = _current;
          final t = raw.clamp(0.0, 1.0);
          final dx = _sign(context) * widget.panelWidth * t;
          // Clip: the shifted row must not paint its title over the
          // card border/edge while the actions are revealed.
          return ClipRect(
            child: Stack(
            children: [
              Positioned.fill(
                child: Material(
                  key: const ValueKey('swipe_actions_panel'),
                  color: Theme.of(context).cardColor,
                ),
              ),
              Positioned.fill(
                // Closed (or closing) panel buttons are invisible: keep
                // them out of the semantics tree so TalkBack does not land
                // on actions it cannot see. The custom actions above are
                // the screen-reader path to the same operations.
                child: ExcludeSemantics(
                  excluding: _open < 0.99,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: SizedBox(
                      width: widget.panelWidth,
                      // Transparent Material above the panel surface so
                      // the buttons' ink splashes paint visibly instead
                      // of on an ancestor hidden behind the panel.
                      child: Material(
                        type: MaterialType.transparency,
                        child: Row(
                          children: [
                            for (var i = 0; i < widget.actions.length; i++)
                              Expanded(
                                child: _SwipeButton(
                                  action: widget.actions[i],
                                  appear: ((t * widget.actions.length) - i).clamp(
                                    0.0,
                                    1.0,
                                  ),
                                  // Gated on the target rather than on the
                                  // animated value: waiting for the 200 ms settle
                                  // to reach 0.99 left the buttons dead for ~160 ms
                                  // after the row had visibly opened, so a quick
                                  // swipe-then-tap did nothing at all.
                                  enabled: _open >= 0.99,
                                  onUsed: () => _animateTo(0),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Transform.translate(
                offset: Offset(dx, 0),
                // Opaque row surface: the sliding content must fully
                // cover the actions panel, never show clipped text
                // and the amount through each other. Material, not
                // ColoredBox: the row is a ListTile (TxnTile), which
                // asserts against a colored box between it and its
                // Material ancestor — its ink would be invisible.
                child: Material(
                  color: Theme.of(context).cardColor,
                  child: raw > 0.02
                      ? GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _animateTo(0),
                          child: child,
                        )
                      : child,
                ),
              ),
            ],
            ),
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _SwipeButton extends StatelessWidget {
  const _SwipeButton({
    required this.action,
    required this.appear,
    required this.enabled,
    required this.onUsed,
  });

  final SwipeAction action;
  final double appear;
  final bool enabled;
  final VoidCallback onUsed;

  @override
  Widget build(BuildContext context) {
    final e = Curves.easeOutBack.transform(appear);
    return Opacity(
      opacity: appear.clamp(0.0, 1.0),
      child: Transform.scale(
        scale: 0.4 + 0.6 * e,
        child: Semantics(
          button: true,
          label: action.label.tr,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: enabled
                ? () {
                    onUsed();
                    action.onTap();
                  }
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: Taps.icon,
                minHeight: Taps.minHeight,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: action.color.withValues(alpha: 0.13),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(action.icon, size: 18, color: action.color),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      action.label.tr,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: FontSizes.caption,
                        fontWeight: FontWeight.w700,
                        color: action.color,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------- Shared entry-form sections ----------------
// The transaction entry page and the SMS review sheet share these pieces
// so the two record flows look like one flow, wherever they appear.

/// One line of kind tiles, color-coded exactly like the ledger rows, so a
/// selection is confirmed at a glance while the keyboard is open on the
/// amount.
class TxnKindStrip extends StatelessWidget {
  const TxnKindStrip({
    super.key,
    required this.kinds,
    required this.selected,
    required this.onSelect,
  });

  final List<TxnKind> kinds;
  final TxnKind selected;
  final ValueChanged<TxnKind> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 50,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        children: [
          for (final k in kinds)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: TxnKindTile(
                kind: k,
                selected: selected == k,
                onSelect: () => onSelect(k),
              ),
            ),
        ],
      ),
    );
  }
}

/// One kind tile: the kind's accent color carries the selection.
class TxnKindTile extends StatelessWidget {
  const TxnKindTile({
    super.key,
    required this.kind,
    required this.selected,
    required this.onSelect,
  });

  final TxnKind kind;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onSurface = theme.colorScheme.onSurface;
    final color = kind.colorIn(SemanticColors.of(context));
    return Semantics(
      button: true,
      selected: selected,
      label: kind.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(13),
        onTap: () {
          Haptics.selection();
          onSelect();
        },
        child: AnimatedContainer(
          duration: Motion.adaptive(context, Motion.quick),
          constraints: const BoxConstraints(minHeight: Taps.minHeight),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: selected
                ? color.withValues(alpha: 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: selected
                  ? color.withValues(alpha: 0.5)
                  : theme.dividerColor,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                kind.icon,
                size: 17,
                color: selected ? color : SemanticColors.of(context).muted,
              ),
              const SizedBox(height: 2),
              Text(
                kind.shortLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: FontSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: selected ? color : onSurface.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small section caption; [label] is a localization key.
class SectionCaption extends StatelessWidget {
  const SectionCaption(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        label.tr,
        style: TextStyle(
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w700,
          color: SemanticColors.of(context).muted,
        ),
      ),
    );
  }
}

/// One horizontal strip of chips. A fixed height keeps the layout from
/// jumping when a strip appears or disappears.
class ChipStrip extends StatelessWidget {
  const ChipStrip({super.key, required this.chips});

  final List<Widget> chips;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: Taps.minHeight,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.zero,
        children: [
          for (final chip in chips)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: chip,
            ),
        ],
      ),
    );
  }
}

/// A tappable preset chip: recent-entry repeats, contacts, and the "see
/// all" / "add" openers. Long labels ellipsize inside a fixed width so a
/// strip always stays exactly one line.
class PresetChip extends StatelessWidget {
  const PresetChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    super.key,
  });

  final IconData icon;

  /// Plain display text: already translated for keys, or user data (a
  /// contact name) that must not be translated.
  final String label;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) => AppChip(
    icon: icon,
    selected: selected,
    semanticLabel: label,
    onTap: onTap,
    label: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
  );
}

/// Live balance of a selected contact, so "how much do they owe" is
/// answered without leaving the form.
class ContactBalanceCard extends StatelessWidget {
  const ContactBalanceCard({
    super.key,
    required this.customer,
    required this.balance,
  });

  final Customer customer;
  final double balance;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.15)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.account_balance_wallet_outlined,
            size: 16,
            color: SemanticColors.of(context).primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              customer.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: FontSizes.caption,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          MoneyText(
            balance,
            signed: true,
            style: TextStyle(
              fontSize: FontSizes.caption,
              fontWeight: FontWeight.w700,
              color: balance > 0.5
                  ? SemanticColors.of(context).expense
                  : balance < -0.5
                  ? SemanticColors.of(context).info
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
