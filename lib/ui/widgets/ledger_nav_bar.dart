import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import '../design.dart';

/// One destination of [LedgerNavBar].
class LedgerNavDestination {
  const LedgerNavDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

/// Floating pill bottom navigation (the MRM-PG pattern): a solid card pill
/// hovering above the bottom edge, the selected destination filled with the
/// solid accent and its label/icon in the on-accent pair. The indicator
/// stretches elastically between destinations; RTL mirrors the travel so
/// the pill always lands on the tapped cell. It never hides on scroll —
/// five destinations, always one tap away.
class LedgerNavBar extends StatefulWidget {
  const LedgerNavBar({
    super.key,
    required this.index,
    required this.onDestinationSelected,
    required this.destinations,
  });

  final int index;
  final ValueChanged<int> onDestinationSelected;
  final List<LedgerNavDestination> destinations;

  @override
  State<LedgerNavBar> createState() => _LedgerNavBarState();
}

class _LedgerNavBarState extends State<LedgerNavBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pill = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    value: 1,
  );
  // Leading edge arrives first, trailing edge catches up: the span between
  // the two curves is what makes the pill stretch like elastic.
  late final CurvedAnimation _fast = CurvedAnimation(
    parent: _pill,
    curve: const Interval(0, 0.55, curve: Curves.easeOutCubic),
  );
  late final CurvedAnimation _slow = CurvedAnimation(
    parent: _pill,
    curve: const Interval(0.30, 1.0, curve: Curves.easeOutQuint),
  );
  int _from = 0;

  @override
  void initState() {
    super.initState();
    _from = widget.index;
  }

  @override
  void didUpdateWidget(LedgerNavBar old) {
    super.didUpdateWidget(old);
    if (old.index != widget.index) {
      _from = old.index;
      // Reduced motion (and tests): the pill is simply on the new cell —
      // no elastic travel, no icon bounce.
      if (Motion.on(context)) {
        _pill.forward(from: 0);
      } else {
        _pill.value = 1;
      }
    }
  }

  @override
  void dispose() {
    _fast.dispose();
    _slow.dispose();
    _pill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = SemanticColors.of(context);
    final n = widget.destinations.length;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Material(
          color: semantic.card,
          elevation: 6,
          shadowColor: Colors.black.withValues(alpha: 0.18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(30),
            side: BorderSide(color: semantic.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            height: 60,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final cellW = constraints.maxWidth / n;
                // The Row lays cells out in the ambient text direction, but
                // `Positioned.left` is always physical: mirror the centers
                // in RTL or the pill lands on the wrong tab.
                final rtl = Directionality.of(context) == TextDirection.rtl;
                double centerOf(int i) {
                  final c = (i + 0.5) * cellW;
                  return rtl ? constraints.maxWidth - c : c;
                }

                return Stack(
                  children: [
                    // Solid accent pill; leading edge arrives first, the
                    // trailing edge catches up (elastic stretch).
                    AnimatedBuilder(
                      animation: _pill,
                      builder: (context, _) {
                        final a = lerpDouble(
                          centerOf(_from),
                          centerOf(widget.index),
                          _fast.value,
                        )!;
                        final b = lerpDouble(
                          centerOf(_from),
                          centerOf(widget.index),
                          _slow.value,
                        )!;
                        // Visual pill nearly fills the cell (44 tall,
                        // inset 4 each side): the old 10dp inset made
                        // the pill narrower than «داشبورد», so the
                        // label spilled onto the card and read as
                        // clipped under the selected circle. The
                        // InkWell cell keeps the full 60dp tap target.
                        final left = math.min(a, b) - cellW / 2 + 4;
                        final width =
                            (math.max(a, b) - math.min(a, b)) + cellW - 8;
                        return Positioned(
                          left: left,
                          top: 8,
                          width: width,
                          height: 44,
                          child: DecoratedBox(
                            key: const ValueKey('nav_selected_pill'),
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(22),
                            ),
                          ),
                        );
                      },
                    ),
                    Row(
                      children: [
                        for (var i = 0; i < n; i++)
                          Expanded(child: _cell(context, i)),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _cell(BuildContext context, int i) {
    final scheme = Theme.of(context).colorScheme;
    final dest = widget.destinations[i];
    final selected = i == widget.index;
    final labelColor = selected ? scheme.onPrimary : scheme.onSurfaceVariant;

    return Semantics(
      button: true,
      selected: selected,
      label: dest.label,
      // No `Tooltip`: the destination's name is already printed under its icon
      // and repeated in the semantics label, so all the tooltip added was a
      // long-press recognizer competing in the gesture arena on every cell of
      // the bar — and a bubble repeating the text the user is looking at.
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        splashColor: scheme.onPrimary.withValues(alpha: 0.12),
        highlightColor: scheme.onPrimary.withValues(alpha: 0.08),
        onTap: () => widget.onDestinationSelected(i),
        child: SizedBox.expand(
          // The selected icon bounces once while the pill travels. Scaling the
          // content instead of the cell keeps the tap target exactly one cell
          // wide: an InkWell scaled up 22% reaches into its neighbours, so a
          // quick second tap can land on the tab that just bounced.
          child: AnimatedBuilder(
            animation: _pill,
            builder: (context, child) {
              final bounce = selected && _pill.value < 1
                  ? math.sin(math.min(_pill.value / 0.65, 1.0) * math.pi)
                  : 0.0;
              return Transform.scale(scale: 1 + 0.22 * bounce, child: child);
            },
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  selected ? dest.selectedIcon : dest.icon,
                  size: 20,
                  color: labelColor,
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      dest.label,
                      maxLines: 1,
                      softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Vazirmatn',
                      fontSize: FontSizes.caption,
                      height: 1.1,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                        color: labelColor,
                      ),
                    ),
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
