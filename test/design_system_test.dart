import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/ui/design.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/ledger_nav_bar.dart';
import 'package:poolland/ui/widgets/widgets.dart';

double _contrast(Color fg, Color bg) {
  final a = fg.computeLuminance();
  final b = bg.computeLuminance();
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

Color _tint(Color fg, Color bg, double alpha) =>
    Color.alphaBlend(fg.withValues(alpha: alpha), bg);

void main() {
  group('MoneyText signed colour precedence', () {
    Future<Color?> pumpColor(WidgetTester tester, Widget child) async {
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
      );
      return tester.widget<Text>(find.byType(Text)).style?.color;
    }

    testWidgets('explicit style colour wins over signed default', (
      tester,
    ) async {
      // A debtor's positive balance styled rose must not turn green.
      final color = await pumpColor(
        tester,
        const MoneyText(
          500000,
          signed: true,
          style: TextStyle(color: Colors.pink),
        ),
      );
      expect(color, Colors.pink);
    });

    testWidgets('signed default applies without a style colour', (
      tester,
    ) async {
      final color = await pumpColor(
        tester,
        const MoneyText(500000, signed: true),
      );
      expect(color, SemanticColors.light.revenue);
    });

    testWidgets('explicit positive colour overrides the style', (
      tester,
    ) async {
      final color = await pumpColor(
        tester,
        const MoneyText(
          500000,
          signed: true,
          style: TextStyle(color: Colors.pink),
          positiveColor: Colors.teal,
        ),
      );
      expect(color, Colors.teal);
    });
  });

  group('semantic color pairs are AA in both themes', () {
    for (final (name, theme, semantic) in [
      ('light', AppTheme.light(), SemanticColors.light),
      ('dark', AppTheme.dark(), SemanticColors.dark),
    ]) {
      test(name, () {
        final roles = <String, Color>{
          'primary': semantic.primary,
          'revenue': semantic.revenue,
          'expense': semantic.expense,
          'warning': semantic.warning,
          'info': semantic.info,
          'receivable': semantic.receivable,
          'payable': semantic.payable,
          'cash': semantic.cash,
          'danger': semantic.danger,
          'muted': semantic.muted,
        };
        for (final entry in roles.entries) {
          for (final bg in [semantic.card, semantic.background]) {
            expect(
              _contrast(entry.value, bg),
              greaterThanOrEqualTo(4.5),
              reason: '$name ${entry.key} on surface',
            );
          }
          // TagChip/AppChip treatment: role text on its own 12% tint.
          expect(
            _contrast(
              entry.value,
              _tint(entry.value, semantic.card, 0.12),
            ),
            greaterThanOrEqualTo(4.5),
            reason: '$name ${entry.key} on its tint',
          );
        }
        for (final fill in semantic.chartPalette) {
          expect(_contrast(semantic.onChartPalette, fill),
              greaterThanOrEqualTo(4.5));
          expect(_contrast(fill, semantic.card), greaterThanOrEqualTo(4.5));
        }
        expect(
          _contrast(semantic.onDangerFill, semantic.dangerFill),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _contrast(Colors.white, semantic.snackBackground),
          greaterThanOrEqualTo(4.5),
        );
        final scheme = theme.colorScheme;
        expect(_contrast(scheme.onPrimary, scheme.primary),
            greaterThanOrEqualTo(4.5));
        expect(_contrast(scheme.onPrimaryContainer, scheme.primaryContainer),
            greaterThanOrEqualTo(4.5));
        expect(theme.extension<SemanticColors>(), semantic);
      });
    }
  });

  test('type scale is six sizes with a 12 floor', () {
    expect(
      [
        FontSizes.caption,
        FontSizes.body,
        FontSizes.title,
        FontSizes.headline,
        FontSizes.display,
        FontSizes.hero,
      ],
      [12, 14, 16, 20, 24, 32],
    );
    expect(Taps.minHeight, 48);
    expect(Taps.icon, 48);
  });

  test('no hardcoded fontSize/Color or emoji UI outside the tokens', () {
    final offenders = <String>[];
    for (final entity in Directory('lib/ui').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final name = entity.path.split('/').last;
      final text = entity.readAsStringSync();
      if (name != 'design.dart' && name != 'theme.dart') {
        if (RegExp(r'fontSize:\s*[0-9]').hasMatch(text)) {
          offenders.add('${entity.path}: literal fontSize');
        }
        if (text.contains('Color(0x')) {
          offenders.add('${entity.path}: literal Color');
        }
        if (text.contains('VisualDensity.compact') ||
            text.contains('MaterialTapTargetSize.shrinkWrap')) {
          offenders.add('${entity.path}: sub-48 density');
        }
      }
      for (final rune in text.runes) {
        if (rune >= 0x1F000 || (rune >= 0x2600 && rune <= 0x27BF)) {
          offenders.add('${entity.path}: emoji U+${rune.toRadixString(16)}');
          break;
        }
      }
    }
    expect(offenders, isEmpty);
  });

  Widget wrap(Widget child, {TextDirection dir = TextDirection.rtl}) =>
      MaterialApp(
        theme: AppTheme.light(),
        home: Directionality(
          textDirection: dir,
          child: Scaffold(body: Center(child: child)),
        ),
      );

  testWidgets('chip and segmented controls are at least 48dp tall',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppChoiceChip(
              label: const Text('All'),
              selected: true,
              onSelected: (_) {},
            ),
            AppChip(label: const Text('Quick'), onTap: () {}),
            AppSegmented<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Income')),
                ButtonSegment(value: false, label: Text('Expense')),
              ],
              selected: const {true},
              onSelectionChanged: (_) {},
            ),
          ],
        ),
      ),
    );
    expect(tester.getSize(find.byType(AppChoiceChip)).height,
        greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byType(AppChip).last).height,
        greaterThanOrEqualTo(48));
    expect(tester.getSize(find.byType(AppSegmented<bool>)).height,
        greaterThanOrEqualTo(48));
  });

  testWidgets('floating pill nav: RTL cells tap the right destination',
      (tester) async {
    var selected = 0;
    await tester.pumpWidget(
      wrap(
        StatefulBuilder(
          builder: (context, setState) => Align(
            alignment: Alignment.bottomCenter,
            child: LedgerNavBar(
              index: selected,
              onDestinationSelected: (i) => setState(() => selected = i),
              destinations: const [
                LedgerNavDestination(
                  icon: Icons.dashboard_outlined,
                  selectedIcon: Icons.dashboard_rounded,
                  label: 'One',
                ),
                LedgerNavDestination(
                  icon: Icons.people_outline_rounded,
                  selectedIcon: Icons.people_rounded,
                  label: 'Two',
                ),
                LedgerNavDestination(
                  icon: Icons.insights_outlined,
                  selectedIcon: Icons.insights_rounded,
                  label: 'Three',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final bar = tester.getRect(find.byType(LedgerNavBar));
    // Selected pill visual is 44 tall and nearly fills the cell so the
    // label fits inside it; cell target stays full.
    expect(
      tester.getSize(find.byKey(const ValueKey('nav_selected_pill'))).height,
      44,
    );
    // Floating: inset from both edges, and the pill itself is 64 tall.
    expect(bar.left, 0); // outer widget spans; padding is inside
    expect(bar.height, greaterThanOrEqualTo(64));
    // In RTL the first destination is on the right, the last on the left.
    await tester.tapAt(Offset(bar.left + bar.width * 0.5 / 3, bar.center.dy));
    await tester.pumpAndSettle();
    expect(selected, 2);
    await tester.tapAt(Offset(bar.left + bar.width * 2.5 / 3, bar.center.dy));
    await tester.pumpAndSettle();
    expect(selected, 0);
  });
}
