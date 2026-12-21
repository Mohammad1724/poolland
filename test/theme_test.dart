import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/ui/theme.dart';

void main() {
  test('themes are cached instances, not rebuilt per call', () {
    expect(identical(AppTheme.light(), AppTheme.light()), isTrue);
    expect(identical(AppTheme.dark(), AppTheme.dark()), isTrue);
  });

  test('Chip and list-tile text have readable contrast in both themes', () {
    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      final chips = theme.chipTheme;
      final chipBackground = chips.backgroundColor!;
      final selectedBackground = chips.selectedColor!;

      expect(
        _contrast(chips.labelStyle!.color!, chipBackground),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(chips.secondaryLabelStyle!.color!, selectedBackground),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(theme.listTileTheme.titleTextStyle!.color!, theme.cardColor),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(
          theme.listTileTheme.subtitleTextStyle!.color!,
          theme.cardColor,
        ),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        _contrast(
          theme.inputDecorationTheme.hintStyle!.color!,
          theme.inputDecorationTheme.fillColor!,
        ),
        greaterThanOrEqualTo(4.5),
      );
    }
  });
}

double _contrast(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  final lighter = math.max(a, b);
  final darker = math.min(a, b);
  return (lighter + 0.05) / (darker + 0.05);
}
