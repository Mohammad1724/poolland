import '../data/models.dart';
import 'format_utils.dart';
import 'localization.dart';

/// Global currency registry and display preferences.
/// Synced from AppSettings at startup and whenever settings change,
/// so simple widgets such as MoneyText can use the active configuration.
class Money {
  Money._();

  static Map<String, CurrencyDef> _map = {
    for (final c in AppSettings.defaultCurrencies) c.code: c,
  };

  static bool persianDigits = false;

  /// The configured base currency. Summary amounts are already converted
  /// to base, so displays that pass no currency must use this — not a
  /// hardcoded IRT, which mislabelled every total after a base change.
  static String baseCurrency = 'IRT';

  static void sync(AppSettings settings) {
    _map = {for (final c in settings.currencies) c.code: c};
    baseCurrency = settings.baseCurrency;
    persianDigits = settings.persianDigits;
    // Dates, clocks, and percentages follow the same preference as money.
    Fmt.persianDigits = settings.persianDigits;
  }

  /// Display definition of [code]. An unknown code (a currency removed
  /// from settings, or one an import produced) is labelled with its own
  /// code instead of masquerading as Toman.
  static CurrencyDef def(String code) =>
      _map[code] ??
      (code.trim().isEmpty || code == 'IRT'
          ? const CurrencyDef(
              code: 'IRT',
              name: 'Toman',
              symbol: 'Toman',
              rateToBase: 1,
            )
          : CurrencyDef(
              code: code,
              name: code,
              symbol: code,
              rateToBase: 1,
              decimals: 2,
            ));

  static String symbol(String code) => def(code).symbol.tr;

  static int decimals(String code) => def(code).decimals;

  static bool get isPersian => Fmt.usePersianDigits;

  /// Format an amount; [withSymbol] can be used to omit the currency
  /// symbol. Without [currency] the amount is read as base currency.
  static String text(
    num amount, {
    String? currency,
    bool withSymbol = true,
    bool signed = false,
    bool compact = false,
    bool? persian,
  }) {
    final cur = currency ?? baseCurrency;
    return compact
        ? Fmt.compactMoney(
            amount,
            symbol: withSymbol ? symbol(cur) : '',
            persian: persian ?? Fmt.usePersianDigits,
          )
        : Fmt.money(
            amount,
            symbol: symbol(cur),
            decimals: decimals(cur),
            persian: persian ?? Fmt.usePersianDigits,
            withSymbol: withSymbol,
            sign: signed,
          );
  }
}
