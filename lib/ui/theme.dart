import 'package:material_ui/material_ui.dart';

import 'design.dart';
import 'motion_kit.dart';

/// Light and dark app themes using the Vazirmatn font
class AppTheme {
  AppTheme._();

  static const seed = Color(0xFF087F78); // Calm, high-contrast teal
  // Semantic role colors live in [SemanticColors] (light/dark AA pairs);
  // the seed is only the Material color-scheme generator + filled primary.

  // Built once: MaterialApp rebuilds on every repository change and
  // used to regenerate both color schemes and the whole theme tree
  // each time, although neither theme ever changes at runtime.
  static final ThemeData _light = _base(
    ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.light),
    SemanticColors.light,
  );
  static final ThemeData _dark = _base(
    ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
    SemanticColors.dark,
  );

  static ThemeData light() => _light;

  static ThemeData dark() => _dark;

  static ThemeData _base(ColorScheme scheme, SemanticColors semantic) {
    final bg = semantic.background;
    final card = semantic.card;
    return ThemeData(
      useMaterial3: true,
      fontFamily: 'Vazirmatn',
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      colorScheme: scheme,
      extensions: [semantic],
      textTheme: const TextTheme(
        displaySmall: TextStyle(fontSize: FontSizes.hero, height: 1.2),
        headlineSmall: TextStyle(fontSize: FontSizes.display, height: 1.25),
        titleLarge: TextStyle(
          fontSize: FontSizes.headline,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: TextStyle(
          fontSize: FontSizes.title,
          fontWeight: FontWeight.w600,
        ),
        bodyMedium: TextStyle(fontSize: FontSizes.body, height: 1.5),
        bodySmall: TextStyle(fontSize: FontSizes.caption, height: 1.5),
        labelLarge: TextStyle(
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w600,
        ),
        labelSmall: TextStyle(fontSize: FontSizes.caption),
      ),
      scaffoldBackgroundColor: bg,
      // Every pushed route turns like a page of the paper ledger this app
      // digitizes; mirrored automatically in RTL.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: LedgerPageTransitionsBuilder(),
          TargetPlatform.iOS: LedgerPageTransitionsBuilder(),
          TargetPlatform.linux: LedgerPageTransitionsBuilder(),
          TargetPlatform.macOS: LedgerPageTransitionsBuilder(),
          TargetPlatform.windows: LedgerPageTransitionsBuilder(),
        },
      ),
      cardColor: card,
      cardTheme: CardThemeData(
        color: card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.card),
          side: BorderSide(color: semantic.border),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.title,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primary.withValues(alpha: 0.12),
        labelTextStyle: WidgetStateProperty.all(
          const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: FontSizes.caption,
            fontWeight: FontWeight.w600,
          ),
        ),
        height: 64,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.all(12),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: semantic.inputFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 15,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: BorderSide(color: semantic.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: BorderSide(color: semantic.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: const BorderSide(color: seed, width: 1.8),
        ),
        labelStyle: const TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
        ),
        hintStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
          color: scheme.onSurfaceVariant,
        ),
      ),
      chipTheme: ChipThemeData(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        backgroundColor: card,
        selectedColor: scheme.primaryContainer,
        secondarySelectedColor: scheme.primaryContainer,
        labelStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.caption,
          color: scheme.onSurface,
        ),
        secondaryLabelStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.caption,
          color: scheme.onPrimaryContainer,
        ),
        checkmarkColor: scheme.onPrimaryContainer,
        iconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.chip)),
        side: BorderSide(color: semantic.border),
      ),
      dividerTheme: DividerThemeData(
        color: semantic.border,
        thickness: 1,
        space: 1,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: semantic.snackBackground,
        // The bar is dark in both themes, so the text is light in both. It is
        // spelled out instead of inherited: the snack bar wraps its content in
        // a `DefaultTextStyle` that *replaces* the ambient one, so a style
        // without a colour left the message to whatever the engine defaults
        // to — readable by luck, not by design.
        contentTextStyle: const TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
        actionTextColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.chip)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.field),
          ),
          textStyle: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: FontSizes.body,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          // Same 52dp height and body text as FilledButton, so a
          // dialog's Cancel/Save pair never sits at two heights or
          // two type sizes.
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.field),
          ),
          side: BorderSide(color: semantic.border),
          textStyle: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: FontSizes.body,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          // 52dp like Filled/Outlined: dialog pairs stay equal.
          minimumSize: const Size(0, 52),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: const TextStyle(
            fontFamily: 'Vazirmatn',
            fontSize: FontSizes.body,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        titleTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.caption,
          color: scheme.onSurfaceVariant,
        ),
      ),
      dialogTheme: DialogThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.card)),
        titleTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.title,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        contentTextStyle: TextStyle(
          fontFamily: 'Vazirmatn',
          fontSize: FontSizes.body,
          color: scheme.onSurface,
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: seed,
        foregroundColor: Colors.white,
        // 48dp visual (the Material default 56 read oversized next to the
        // floating pill nav); the tap target stays a full 48dp.
        sizeConstraints: BoxConstraints.tightFor(width: 48, height: 48),
        extendedSizeConstraints: BoxConstraints.tightFor(height: 48),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, Taps.minHeight)),
          tapTargetSize: MaterialTapTargetSize.padded,
          visualDensity: VisualDensity.standard,
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? scheme.onPrimaryContainer
                : scheme.onSurface,
          ),
          textStyle: WidgetStateProperty.all(
            const TextStyle(
              fontFamily: 'Vazirmatn',
              fontSize: FontSizes.body,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
