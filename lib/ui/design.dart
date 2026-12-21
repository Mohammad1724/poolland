import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/localization.dart';
import '../data/models.dart';

/// Shared layout and typography tokens.
///
/// Shared tokens keep spacing, type, and tap targets predictable across the
/// app. The scale uses a four-point spacing rhythm and readable defaults; dense
/// data can still opt into a smaller label when it is genuinely secondary.
class Insets {
  Insets._();

  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;

  /// Horizontal page padding used by every scrollable list.
  static const EdgeInsets page = EdgeInsets.fromLTRB(16, 8, 16, listBottom);

  /// Bottom padding for scrollable pages so the floating action button never
  /// covers the last row.
  static const double listBottom = 152;
}

/// The type scale: six sizes, nothing below 12 for UI text.
///
/// Every `fontSize` in `lib/ui` names one of these. The single documented
/// exceptions are [chartAxis] (axis tick labels inside a chart plot
/// area, where 12 would collide between neighbouring ticks) and the
/// donut legend name range [legendNameMax]..[legendNameMin] (legend
/// names sit smaller than body text and auto-shrink within that range
/// so a long category name shows in full instead of ellipsizing).
class FontSizes {
  FontSizes._();

  /// Secondary text, badges, metadata. The floor for UI text.
  static const double caption = 12;

  /// Default body text and control labels.
  static const double body = 14;

  /// Section titles, card headers, prominent values.
  static const double title = 16;

  /// Screen and sheet titles.
  static const double headline = 20;

  /// Large values (PIN pad, balances).
  static const double display = 24;

  /// Hero number (dashboard stage 4).
  static const double hero = 32;

  /// EXCEPTION, chart axis ticks only — see the class doc.
  static const double chartAxis = 10;

  /// EXCEPTION, donut legend names only — see the class doc.
  /// The cap a legend name starts at before auto-shrinking.
  static const double legendNameMax = 12.5;

  /// EXCEPTION, donut legend names only — see the class doc.
  /// The floor a legend name auto-shrinks to.
  static const double legendNameMin = 10.5;
}

/// Corner radii for cards, sheets, and fields.
class Radii {
  Radii._();

  static const double field = 14;
  static const double card = 20;
  static const double sheet = 22;

  /// Painted pill of [AppChip] and chip-like controls.
  static const double chip = 12;
}

/// Minimum sizes for tappable controls.
///
/// 48dp is the floor for every tappable control: no `VisualDensity.compact`,
/// no shrink-wrapped tap targets, no sub-48 icon-button constraints. Dense
/// *visual* chips keep a small painted pill inside a 48dp hit area
/// ([AppChip]); non-interactive labels (TagChip-style) are exempt.
class Taps {
  Taps._();

  /// Minimum height of an interactive control; width stays as wide as the
  /// content needs.
  static const double minHeight = 48;

  /// Minimum side of a square icon button.
  static const double icon = 48;
}

/// Shared animation durations; keeping them equal keeps motion coherent.
class Motion {
  Motion._();

  /// Expand/collapse of collapsible sections and inline panels.
  static const Duration expand = Duration(milliseconds: 180);

  /// Small state changes such as a floating action button sliding away.
  static const Duration quick = Duration(milliseconds: 200);

  /// Pushed routes: the "ledger page turn" transition.
  static const Duration page = Duration(milliseconds: 320);

  /// One item of a staggered entrance (list items, dashboard cards).
  static const Duration staggerStep = Duration(milliseconds: 28);

  /// Master switch for the motion kit (page turn, stagger, odometer,
  /// celebration, sheets). Widget tests flip it off so suites stay
  /// deterministic: no overlays, no pending stagger timers, no loops, and
  /// values settle instantly. Production never touches it.
  static bool motionEnabled = true;

  /// Whether continuously running "ambient" motion (breathing gradients,
  /// shimmer sweeps, spinning coins) may play: the kit must be enabled and
  /// the user must not have asked for reduced motion.
  static bool ambientOn(BuildContext context) =>
      motionEnabled && !reduced(context);

  /// Whether the operating system asked for reduced motion.
  ///
  /// Aspect-scoped (`MediaQuery.maybeDisableAnimationsOf`) rather than a whole
  /// `MediaQuery` dependency: a transition that reads this must not rebuild
  /// every time the keyboard opens or the device rotates. Safe without a
  /// `MediaQuery` ancestor, which the `maybe` variant guarantees.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// Whether any of the kit's motion may play at all.
  static bool on(BuildContext context) => motionEnabled && !reduced(context);

  /// Respect the operating system's reduced-motion preference.
  ///
  /// Aspect-scoped like [reduced], so the hundreds of call sites do not each
  /// register a whole-`MediaQuery` dependency and rebuild when the keyboard
  /// opens, the device rotates, or the system UI insets change.
  static Duration adaptive(BuildContext context, Duration duration) =>
      reduced(context) ? Duration.zero : duration;
}

/// Staggered entrance: fade + rise, with an index-based delay.
///
/// Used for list items and cards so a freshly built page "arrives" instead of
/// popping. Only plays on first mount of each item; widget tests skip it via
/// [Motion.motionEnabled].
class EnterMotion extends StatefulWidget {
  const EnterMotion({
    super.key,
    required this.child,
    this.index = 0,
    this.rise = 12,
    this.staggerCap = 8,
  });

  final Widget child;
  final int index;
  final double rise;
  final int staggerCap;

  @override
  State<EnterMotion> createState() => _EnterMotionState();
}

class _EnterMotionState extends State<EnterMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion: the item is simply there, no fade/rise/stagger.
    if (Motion.reduced(context)) {
      _c.stop();
      _c.value = 1;
    }
  }

  @override
  void initState() {
    super.initState();
    if (!Motion.motionEnabled || widget.index > widget.staggerCap) {
      // Past the cap the item mounted by scrolling, not by the page
      // arriving: it appears at once instead of fading in late under the
      // user's finger.
      _c.value = 1;
      return;
    }
    final delay = Duration(milliseconds: 28 * widget.index);
    if (delay == Duration.zero) {
      _c.forward();
    } else {
      Future.delayed(delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!Motion.on(context)) return widget.child;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        if (_c.value >= 1.0) return child!;
        final t = Curves.easeOutCubic.transform(_c.value);
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, widget.rise * (1 - t)),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Paper-slip entrance: an item drops into place like a slip falling into a
/// tray — a slight tilt that straightens itself with a soft overshoot.
class SlipIn extends StatefulWidget {
  const SlipIn({super.key, required this.child, this.index = 0});

  final Widget child;
  final int index;

  @override
  State<SlipIn> createState() => _SlipInState();
}

class _SlipInState extends State<SlipIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _c.stop();
      _c.value = 1;
    }
  }

  @override
  void initState() {
    super.initState();
    if (!Motion.motionEnabled) {
      _c.value = 1;
      return;
    }
    final delay = Duration(milliseconds: 40 * math.min(widget.index, 6));
    if (delay == Duration.zero) {
      _c.forward();
    } else {
      Future.delayed(delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!Motion.on(context)) return widget.child;
    return AnimatedBuilder(
      animation: _c,
      builder: (context, child) {
        if (_c.value >= 1.0) return child!;
        final t = Curves.easeOutBack.transform(_c.value);
        return Opacity(
          opacity: _c.value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, -16 * (1 - t)),
            child: Transform.rotate(angle: -0.035 * (1 - t), child: child),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Category-donut palette (approved mockup colours, in slice order:
/// purple, blue, green, orange, then pink/teal for extra slices) and
/// the percent pill that sits on the largest slice. Kept here so the
/// donut widget carries no literal colours.
class DonutColors {
  DonutColors._();

  static const List<Color> palette = [
    Color(0xFF8A5CF6), // purple
    Color(0xFF1597E5), // blue
    Color(0xFF20B26B), // green
    Color(0xFFFF7A00), // orange
    Color(0xFFEC4899), // pink
    Color(0xFF14B8A6), // teal
  ];

}

/// Semantic colors with a light and a dark value per role.
///
/// Every foreground role is AA (≥4.5:1) for normal text on its theme's card
/// and scaffold colors, and on its own 12%-alpha tint over the card (the
/// TagChip/[AppChip] treatment) — verified in `test/design_system_test.dart`.
/// Screens read these via `SemanticColors.of(context)` instead of hardcoding
/// a hex that was only ever checked against one theme.
class SemanticColors extends ThemeExtension<SemanticColors> {
  const SemanticColors({
    required this.primary,
    required this.revenue,
    required this.expense,
    required this.warning,
    required this.info,
    required this.receivable,
    required this.payable,
    required this.cash,
    required this.danger,
    required this.dangerFill,
    required this.onDangerFill,
    required this.muted,
    required this.chartPalette,
    required this.onChartPalette,
    required this.background,
    required this.card,
    required this.border,
    required this.inputFill,
    required this.snackBackground,
  });

  /// Brand teal as *text/icon* foreground (darker than the fill seed in
  /// light mode so it stays AA on its own tint).
  final Color primary;
  final Color revenue;
  final Color expense;
  final Color warning;
  final Color info;
  final Color receivable;
  final Color payable;
  final Color cash;

  /// Destructive foreground (text/icon).
  final Color danger;

  /// Destructive filled-button background + its foreground (AA pair).
  final Color dangerFill;
  final Color onDangerFill;

  /// Secondary text that must stay AA (replaces low-alpha onSurface text).
  final Color muted;

  /// Money a customer owes us: one colour everywhere it appears
  /// (debtor rows, receivables totals, the detail status card) —
  /// the same rose as [expense], never the teal [receivable] accent.
  Color get debtor => expense;

  /// A settled (zero) balance: readable green, never faded text.
  Color get settled => revenue;

  /// Money we owe a customer: the [payable] indigo everywhere
  /// (creditor rows and payables totals alike), not [info] blue.
  Color get creditor => payable;

  /// Categorical chart fills; [onChartPalette] is AA on every entry (pie
  /// percent badges), and every entry is AA as text on the card (legends).
  final List<Color> chartPalette;
  final Color onChartPalette;

  /// Surface pair the foreground roles are AA-checked against.
  final Color background;
  final Color card;
  final Color border;
  final Color inputFill;

  /// Dark bar in both themes; white text on it is AA in both.
  final Color snackBackground;

  static const light = SemanticColors(
    primary: Color(0xFF065F5A),
    revenue: Color(0xFF166534),
    expense: Color(0xFFBE123C),
    warning: Color(0xFF92400E),
    info: Color(0xFF1D4ED8),
    receivable: Color(0xFF0F766E),
    payable: Color(0xFF4338CA),
    cash: Color(0xFF6D28D9),
    danger: Color(0xFFBE123C),
    dangerFill: Color(0xFFBE123C),
    onDangerFill: Colors.white,
    muted: Color(0xFF475569),
    chartPalette: [
      Color(0xFF0F766E),
      Color(0xFF4338CA),
      Color(0xFF92400E),
      Color(0xFFBE185D),
      Color(0xFF6D28D9),
      Color(0xFF15803D),
      Color(0xFF0369A1),
      Color(0xFFC2410C),
    ],
    onChartPalette: Colors.white,
    background: Color(0xFFF7F8FA),
    card: Colors.white,
    border: Color(0xFFE1E6F0),
    inputFill: Color(0xFFF8FAFB),
    snackBackground: Color(0xFF1F2937),
  );

  static const dark = SemanticColors(
    primary: Color(0xFF5EEAD4),
    revenue: Color(0xFF4ADE80),
    expense: Color(0xFFFB7185),
    warning: Color(0xFFFBBF24),
    info: Color(0xFF60A5FA),
    receivable: Color(0xFF2DD4BF),
    payable: Color(0xFFA5B4FC),
    cash: Color(0xFFC4B5FD),
    danger: Color(0xFFFB7185),
    dangerFill: Color(0xFFBE123C),
    onDangerFill: Colors.white,
    muted: Color(0xFF94A3B8),
    chartPalette: [
      Color(0xFF2DD4BF),
      Color(0xFFA5B4FC),
      Color(0xFFFBBF24),
      Color(0xFFF9A8D4),
      Color(0xFFC4B5FD),
      Color(0xFF4ADE80),
      Color(0xFF38BDF8),
      Color(0xFFFDBA74),
    ],
    onChartPalette: Color(0xFF0B1220),
    background: Color(0xFF0B1220),
    card: Color(0xFF141D31),
    border: Color(0xFF2A3A5A),
    inputFill: Color(0xFF1B2540),
    snackBackground: Color(0xFF23304A),
  );

  static SemanticColors of(BuildContext context) =>
      Theme.of(context).extension<SemanticColors>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  SemanticColors copyWith({
    Color? primary,
    Color? revenue,
    Color? expense,
    Color? warning,
    Color? info,
    Color? receivable,
    Color? payable,
    Color? cash,
    Color? danger,
    Color? dangerFill,
    Color? onDangerFill,
    Color? muted,
    List<Color>? chartPalette,
    Color? onChartPalette,
    Color? background,
    Color? card,
    Color? border,
    Color? inputFill,
    Color? snackBackground,
  }) => SemanticColors(
    primary: primary ?? this.primary,
    revenue: revenue ?? this.revenue,
    expense: expense ?? this.expense,
    warning: warning ?? this.warning,
    info: info ?? this.info,
    receivable: receivable ?? this.receivable,
    payable: payable ?? this.payable,
    cash: cash ?? this.cash,
    danger: danger ?? this.danger,
    dangerFill: dangerFill ?? this.dangerFill,
    onDangerFill: onDangerFill ?? this.onDangerFill,
    muted: muted ?? this.muted,
    chartPalette: chartPalette ?? this.chartPalette,
    onChartPalette: onChartPalette ?? this.onChartPalette,
    background: background ?? this.background,
    card: card ?? this.card,
    border: border ?? this.border,
    inputFill: inputFill ?? this.inputFill,
    snackBackground: snackBackground ?? this.snackBackground,
  );

  @override
  SemanticColors lerp(ThemeExtension<SemanticColors>? other, double t) {
    if (other is! SemanticColors) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return SemanticColors(
      primary: c(primary, other.primary),
      revenue: c(revenue, other.revenue),
      expense: c(expense, other.expense),
      warning: c(warning, other.warning),
      info: c(info, other.info),
      receivable: c(receivable, other.receivable),
      payable: c(payable, other.payable),
      cash: c(cash, other.cash),
      danger: c(danger, other.danger),
      dangerFill: c(dangerFill, other.dangerFill),
      onDangerFill: c(onDangerFill, other.onDangerFill),
      muted: c(muted, other.muted),
      chartPalette: [
        for (var i = 0; i < chartPalette.length; i++)
          c(chartPalette[i], other.chartPalette[i % other.chartPalette.length]),
      ],
      onChartPalette: c(onChartPalette, other.onChartPalette),
      background: c(background, other.background),
      card: c(card, other.card),
      border: c(border, other.border),
      inputFill: c(inputFill, other.inputFill),
      snackBackground: c(snackBackground, other.snackBackground),
    );
  }
}

/// The one filter-panel group label («مرتب‌سازی بر اساس», «فیلتر»):
/// caption, bold, [SemanticColors.muted] — panels used to hand-roll
/// this at three weights/alphas.
class FilterPanelLabel extends StatelessWidget {
  const FilterPanelLabel(this.label, {super.key});

  /// English source string; translated here like [SectionTitle].
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: Insets.xs),
    child: Text(
      label.tr,
      style: TextStyle(
        fontSize: FontSizes.caption,
        fontWeight: FontWeight.w700,
        color: SemanticColors.of(context).muted,
      ),
    ),
  );
}

/// The one segmented control. Wraps [SegmentedButton] with the design
/// system's floor baked in: 48dp tall, padded tap target, standard density,
/// [FontSizes.body] labels — call sites cannot shrink it back down.
class AppSegmented<T> extends StatelessWidget {
  const AppSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onSelectionChanged,
    this.showSelectedIcon = false,
    this.style,
  });

  final List<ButtonSegment<T>> segments;
  final Set<T> selected;
  final ValueChanged<Set<T>>? onSelectionChanged;
  final bool showSelectedIcon;

  /// Extra styling; the 48dp floor below always wins over it.
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) {
    final enforced = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, Taps.minHeight)),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      textStyle: const WidgetStatePropertyAll(
        TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    return SegmentedButton<T>(
      segments: segments,
      selected: selected,
      onSelectionChanged: onSelectionChanged,
      showSelectedIcon: showSelectedIcon,
      style: (style ?? const ButtonStyle()).merge(enforced),
    );
  }
}

/// The one chip. A compact painted pill inside a guaranteed 48×48 hit area,
/// used directly and underneath [AppChoiceChip]/[AppFilterChip] and the
/// feature chips (quick buttons, presets, shortcuts).
class AppChip extends StatelessWidget {
  const AppChip({
    super.key,
    required this.label,
    this.icon,
    this.trailing,
    this.selected = false,
    this.accent,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
    this.tooltip,
    this.tinted = false,
  });

  final Widget label;
  final IconData? icon;
  final Widget? trailing;
  final bool selected;

  /// Role color for the selected state; defaults to the semantic primary.
  final Color? accent;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final String? tooltip;

  /// Keep the accent foreground/tint even when unselected (quick buttons
  /// are color-coded by direction before any selection exists).
  final bool tinted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = this.accent ?? SemanticColors.of(context).primary;
    final foreground = (selected || tinted) ? accent : scheme.onSurface;
    Widget chip = Semantics(
      button: onTap != null,
      selected: selected,
      label: semanticLabel,
      child: InkWell(
        borderRadius: BorderRadius.circular(Radii.chip),
        onTap: onTap,
        onLongPress: onLongPress,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: Taps.icon,
            minHeight: Taps.minHeight,
          ),
          // widthFactor/heightFactor 1: a bare Center expands to the
          // full available width in a Wrap/Row, making every chip a
          // full-width row. The chip must hug its content (the 48dp
          // floor above still applies); tight constraints from an
          // Expanded parent still stretch it when intended.
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: AnimatedContainer(
              duration: Motion.adaptive(context, Motion.quick),
              constraints: const BoxConstraints(minHeight: 38),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: selected
                  ? accent.withValues(alpha: 0.14)
                  : tinted
                  ? accent.withValues(alpha: 0.10)
                  : scheme.onSurface.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(Radii.chip),
              border: Border.all(
                color: selected
                    ? accent.withValues(alpha: 0.55)
                    : tinted
                    ? accent.withValues(alpha: 0.28)
                    : scheme.onSurface.withValues(alpha: 0.14),
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 16, color: foreground),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: FontSizes.caption,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: foreground,
                    ),
                    child: label,
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 6), trailing!],
              ],
            ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) chip = Tooltip(message: tooltip!, child: chip);
    return chip;
  }
}

/// [AppChip] with the old `ChoiceChip` call shape, so filter rows migrate
/// mechanically. Density/tap-target arguments of the old widget are gone on
/// purpose: the 48dp floor is not negotiable per call site.
class AppChoiceChip extends StatelessWidget {
  const AppChoiceChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.showCheckmark = true,
    this.avatar,
    this.accent,
    this.icon,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool showCheckmark;
  final Widget? avatar;
  final Color? accent;

  /// Leading icon (scope/kind chips); the selected checkmark, when
  /// shown, takes its place so the chip never grows on selection.
  final IconData? icon;

  @override
  Widget build(BuildContext context) => AppChip(
    label: label,
    selected: selected,
    accent: accent,
    icon: selected && showCheckmark ? Icons.check_rounded : icon,
    trailing: avatar,
    onTap: onSelected == null ? null : () => onSelected!(!selected),
  );
}

/// Same single implementation, filter semantics.
class AppFilterChip extends StatelessWidget {
  const AppFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.showCheckmark = true,
    this.accent,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool showCheckmark;
  final Color? accent;

  @override
  Widget build(BuildContext context) => AppChoiceChip(
    label: label,
    selected: selected,
    onSelected: onSelected,
    showCheckmark: showCheckmark,
    accent: accent,
  );
}

/// Decorative illustration colors (the gold coin). Not text, not semantic:
/// the same metal in both themes, tokenized here so no hex lives in a screen.
class IllustrationColors {
  IllustrationColors._();

  static const coinGradient = [
    Color(0xFFFFE9A8),
    Color(0xFFF2C14E),
    Color(0xFFD99B23),
  ];
  static const coinEdge = Color(0xFF9A6B12);
  static const coinRing = Color(0xFFB9821A);
  static const coinMark = Color(0xFF8A5E10);
}

/// Domain-role colors, resolved against the active theme's semantic pairs
/// (the data layer no longer hardcodes a light-theme hex per enum value).
extension TxnKindSemanticColor on TxnKind {
  Color colorIn(SemanticColors c) => switch (this) {
    TxnKind.income => c.revenue,
    TxnKind.expense => c.expense,
    TxnKind.receive => c.revenue,
    TxnKind.refund => c.warning,
    TxnKind.payablePayment => c.cash,
    // Neutral on purpose: a correction is neither money in nor out,
    // so it must not borrow the revenue/expense colours.
    TxnKind.adjustment => c.muted,
  };
}

extension SubStatusSemanticColor on SubStatus {
  Color colorIn(SemanticColors c) => switch (this) {
    SubStatus.active => c.revenue,
    SubStatus.expiringSoon => c.warning,
    SubStatus.expired => c.expense,
  };
}
