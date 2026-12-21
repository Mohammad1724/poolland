import 'package:material_ui/material_ui.dart';

import '../design.dart';

import '../../core/format_utils.dart';
import '../../core/jalali_utils.dart';

import '../../core/localization.dart';

/// Jalali date picker with no additional package dependencies
Future<DateTime?> showJalaliPicker(
  BuildContext context, {
  required DateTime initial,
  DateTime? firstDate,
  DateTime? lastDate,
}) {
  return showDialog<DateTime>(
    context: context,
    builder: (_) => _JalaliPickerDialog(
      initial: initial,
      firstDate: firstDate,
      lastDate: lastDate,
    ),
  );
}

class _JalaliPickerDialog extends StatefulWidget {
  const _JalaliPickerDialog({
    required this.initial,
    this.firstDate,
    this.lastDate,
  });

  final DateTime initial;
  final DateTime? firstDate;
  final DateTime? lastDate;

  @override
  State<_JalaliPickerDialog> createState() => _JalaliPickerDialogState();
}

class _JalaliPickerDialogState extends State<_JalaliPickerDialog> {
  late int year;
  late int month;
  late DateTime selected;

  @override
  void initState() {
    super.initState();
    final j = J.of(widget.initial);
    year = j.year;
    month = j.month;
    selected = widget.initial;
  }

  void _shiftMonth(int delta) {
    final j = J.of(J.addMonths(J.toDate(year, month, 1), delta));
    setState(() {
      year = j.year;
      month = j.month;
    });
  }

  bool _allowed(int y, int m, int d) {
    final dt = J.toDate(y, m, d);
    if (widget.firstDate != null &&
        dt.isBefore(J.dateOnly(widget.firstDate!))) {
      return false;
    }
    if (widget.lastDate != null && dt.isAfter(J.dateOnly(widget.lastDate!))) {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final length = J.monthLength(year, month);
    final blanks = J.leadingBlanks(year, month);
    final selectedJ = J.of(selected);
    final today = J.today;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Year and month selection
            Row(
              children: [
                IconButton(
                  tooltip: 'Previous year'.tr,
                  onPressed: () => setState(() => year--),
                  icon: Icon(
                    Directionality.of(context) == TextDirection.rtl
                        ? Icons.keyboard_double_arrow_right_rounded
                        : Icons.keyboard_double_arrow_left_rounded,
                    size: 20,
                    textDirection: TextDirection.ltr,
                  ),
                ),
                IconButton(
                  tooltip: 'Previous month'.tr,
                  onPressed: () => _shiftMonth(-1),
                  icon: Icon(
                    Directionality.of(context) == TextDirection.rtl
                        ? Icons.chevron_right_rounded
                        : Icons.chevron_left_rounded,
                    textDirection: TextDirection.ltr,
                  ),
                ),
                Expanded(
                  child: Center(
                    child: Text(
                      // Ordinal, not Fmt.number: a year must never gain a
                      // thousands separator (۱۴۰۵, not ۱٬۴۰۵).
                      '${Fmt.monthName(month)} ${Fmt.ordinal(year)}',
                      style: const TextStyle(
                        fontSize: FontSizes.title,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Next month'.tr,
                  onPressed: () => _shiftMonth(1),
                  icon: Icon(
                    Directionality.of(context) == TextDirection.rtl
                        ? Icons.chevron_left_rounded
                        : Icons.chevron_right_rounded,
                    textDirection: TextDirection.ltr,
                  ),
                ),
                IconButton(
                  tooltip: 'Next year'.tr,
                  onPressed: () => setState(() => year++),
                  icon: Icon(
                    Directionality.of(context) == TextDirection.rtl
                        ? Icons.keyboard_double_arrow_left_rounded
                        : Icons.keyboard_double_arrow_right_rounded,
                    size: 20,
                    textDirection: TextDirection.ltr,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // Weekday names
            Row(
              children: [
                // Localized weekday names (Saturday first): the English
                // list leaked S/S/M initials into the Persian calendar.
                for (var i = 1; i <= 7; i++)
                  Expanded(
                    child: Center(
                      child: Text(
                        Fmt.weekDayName(i).substring(0, 1),
                        style: TextStyle(
                          fontSize: FontSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: SemanticColors.of(context).muted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // Days
            SizedBox(
              height: 288, // 6 rows x 48dp day targets
              child: GridView.count(
                crossAxisCount: 7,
                childAspectRatio: 1.0,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (var i = 0; i < blanks; i++) const SizedBox(),
                  for (var d = 1; d <= length; d++)
                    _DayCell(
                      day: d,
                      semanticLabel: J.dFull(J.toDate(year, month, d)),
                      enabled: _allowed(year, month, d),
                      isSelected:
                          selectedJ.year == year &&
                          selectedJ.month == month &&
                          selectedJ.day == d,
                      isToday: J.sameDay(today, J.toDate(year, month, d)),
                      onTap: () =>
                          Navigator.pop(context, J.toDate(year, month, d)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, J.today),
                  icon: const Icon(Icons.today_rounded, size: 17),
                  label: Text('Today'.tr),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text('Cancel'.tr),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.semanticLabel,
    required this.enabled,
    required this.isSelected,
    required this.isToday,
    required this.onTap,
  });

  final int day;

  /// Full date ("شنبه ۱۲ مهر ۱۴۰۵") for screen readers: a bare day number
  /// does not say which month it belongs to.
  final String semanticLabel;
  final bool enabled;
  final bool isSelected;
  final bool isToday;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final onSurface = scheme.onSurface;

    return Padding(
      padding: const EdgeInsets.all(2),
      child: Semantics(
        button: true,
        selected: isSelected,
        enabled: enabled,
        label: isToday ? '$semanticLabel — ${'Today'.tr}' : semanticLabel,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: enabled ? onTap : null,
          child: Container(
            decoration: BoxDecoration(
              color: isSelected ? primary : colorsOf(isToday, primary),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: Text(
                Fmt.ordinal(day),
                style: TextStyle(
                  fontSize: FontSizes.body,
                  fontWeight: isSelected || isToday
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: isSelected
                      ? scheme.onPrimary
                      : enabled
                      ? onSurface
                      : SemanticColors.of(context).muted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Color? colorsOf(bool today, Color primary) =>
      today ? primary.withValues(alpha: 0.14) : null;
}
