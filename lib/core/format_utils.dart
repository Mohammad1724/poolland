import 'package:intl/intl.dart';

import 'localization.dart';

/// Number, currency, and Jalali date formatting utilities.
class Fmt {
  Fmt._();

  static const _en = 'en_US';
  static final NumberFormat _grouped = NumberFormat('#,##0', _en);
  static final NumberFormat _plainDecimal = NumberFormat('#,##0.##', _en);
  static final NumberFormat _compactDecimal = NumberFormat('#,##0.#', _en);
  static final NumberFormat _percent = NumberFormat('#,##0.#', _en);

  /// Fixed-decimal formats, created once per decimal count.
  ///
  /// `NumberFormat` construction is not free and these helpers format every
  /// amount rendered on screen (often dozens per frame), so the instances are
  /// cached instead of being rebuilt on each call.
  static final Map<int, NumberFormat> _fixedDecimals = {};

  static NumberFormat _fixed(int decimals) => _fixedDecimals.putIfAbsent(
    decimals,
    () => NumberFormat('#,##0.${'0' * decimals}', _en),
  );

  static const _faDigits = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];

  /// Global Persian-digits preference, synced from `AppSettings` by
  /// `Money.sync`. Display helpers that take an optional `persian` flag
  /// follow this when the caller does not override it, so the setting
  /// applies to dates, clocks, and percentages too — not only to money.
  /// Input/export paths keep passing `persian: false` explicitly.
  static bool persianDigits = false;

  /// Persian UI always shows Persian digits, even if an older install
  /// stored the toggle off; English follows the toggle.
  static bool get usePersianDigits =>
      persianDigits || AppLocalization.languageCode == 'fa';

  static bool _fa(bool? persian) => persian ?? usePersianDigits;

  /// Keep a sign glued to its number inside RTL text (bidi isolate), so
  /// «تومان ۱۲-» / «+۰» can never render with the sign stranded.
  static String _signed(String prefix, String body, bool fa) =>
      fa && prefix.isNotEmpty ? '\u2066$prefix$body\u2069' : '$prefix$body';

  /// Convert Latin digits to Persian digits.
  static String toFaDigits(String input) {
    final sb = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final idx = '0123456789'.indexOf(ch);
      sb.write(idx >= 0 ? _faDigits[idx] : ch);
    }
    return sb.toString();
  }

  /// Normalize Persian and Arabic-Indic numerals to Latin digits.
  ///
  /// This is useful for matching phone numbers or IDs that may have been
  /// copied from a Persian-language source while the stored value uses Latin
  /// digits.
  static String normalizeDigits(String input) {
    return String.fromCharCodes(
      input.runes.map((rune) {
        if (rune >= 0x06F0 && rune <= 0x06F9) {
          return rune - 0x06F0 + 0x30;
        }
        if (rune >= 0x0660 && rune <= 0x0669) {
          return rune - 0x0660 + 0x30;
        }
        return rune;
      }),
    );
  }

  /// Use Persian digits and separators when requested.
  static String _localize(String s, bool persian) {
    if (!persian) return s;
    return toFaDigits(s).replaceAll(',', '٬').replaceAll('.', '٫');
  }

  /// Format a number without a currency unit.
  static String number(num value, {int decimals = 0, bool? persian}) {
    final s = decimals > 0
        ? _fixed(decimals).format(value)
        : _grouped.format(value.round());
    return _localize(s, _fa(persian));
  }

  /// Format an amount with an optional currency symbol or code.
  static String money(
    num value, {
    String symbol = 'Toman',
    int decimals = 0,
    bool? persian,
    bool withSymbol = true,
    bool sign = false,
  }) {
    String s;
    if (decimals > 0) {
      s = _fixed(decimals).format(value.abs());
    } else {
      s = _grouped.format(value.abs().round());
    }
    s = _localize(s, _fa(persian));
    final roundedZero = decimals > 0 ? value.abs() < 0.005 : value.abs() < 0.5;
    final prefix = roundedZero
        ? ''
        : sign
        ? (value < 0 ? '−' : '+')
        : (value < 0 ? '−' : '');
    final signed = _signed(prefix, s, _fa(persian));
    if (!withSymbol) return signed;
    // RLI around the whole amount: in RTL the signed number reads first
    // and the unit after it («−۲۱٬۰۰۰ تومان»), never unit-then-sign.
    return _fa(persian) ? '\u2067$signed $symbol\u2069' : '$signed $symbol';
  }

  /// Compact amount for summary cards: 12.5 billion, 340 thousand, and so on.
  static String compactMoney(
    num value, {
    String symbol = 'Toman',
    bool? persian,
  }) {
    final fa = _fa(persian);
    final v = value.abs();
    final (scaled, unitKey) = v >= 1000000000
        ? (v / 1000000000, 'billion')
        : v >= 1000000
        ? (v / 1000000, 'million')
        : v >= 1000
        ? (v / 1000, 'thousand')
        : (v, '');
    final rawNumber = unitKey == 'thousand'
        ? _compactDecimal.format(scaled)
        : _plainDecimal.format(scaled);
    // Middle-dot decimal like percent: Vazirmatn draws ٫ as a slash,
    // so «۱۲٫۸۸ میلیون» read as «12/88» on the phone.
    final number = _localize(rawNumber, fa).replaceAll('٫', '·');
    final sign = value < 0 ? '−' : '';
    // The number alone sits in an LTR isolate (sign glued inside), the
    // unit and symbol follow it in Persian reading order. Without the
    // isolate the bidi algorithm moved the middle dot inside the
    // fraction on the phone: «۱۳·۰۷ میلیون» rendered «۱۳۰·۷» and
    // «۱·۰۴» rendered «۱۰·۴». Never split this number into spans to
    // restyle the dot — that reintroduces the same reordering.
    final isolated = fa ? '\u2066$sign$number\u2069' : '$sign$number';
    final parts = [
      isolated,
      if (unitKey.isNotEmpty) unitKey.tr,
      if (symbol.isNotEmpty) symbol,
    ];
    final body = parts.join(' ');
    return fa ? '\u2067$body\u2069' : body;
  }

  /// Format a decimal input value without grouping separators.
  static String inputNumber(num value, {int decimals = 2}) {
    final s = value.toStringAsFixed(decimals);
    return s.endsWith('.00') && decimals == 2 ? value.toStringAsFixed(0) : s;
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// Format a Jalali date, e.g. 1405/07/12.
  static String date(int y, int m, int d, {bool? persian, String sep = '/'}) {
    final s = '$y$sep${_two(m)}$sep${_two(d)}';
    return (_fa(persian)) ? toFaDigits(s) : s;
  }

  /// Format a long Jalali date, e.g. 12 Mehr 1405.
  static String dateLong(int y, int m, int d, {bool? persian}) {
    final s = '$d ${monthName(m)} $y';
    return (_fa(persian)) ? toFaDigits(s) : s;
  }

  /// Format a Jalali month and year, e.g. Mehr 1405.
  static String monthLabel(int y, int m, {bool? persian}) {
    final s = '${monthName(m)} $y';
    return (_fa(persian)) ? toFaDigits(s) : s;
  }

  static String ordinal(int day, {bool? persian}) {
    final s = '$day';
    return (_fa(persian)) ? toFaDigits(s) : s;
  }

  static const jalaliMonths = <String>[
    'Farvardin',
    'Ordibehesht',
    'Khordad',
    'Tir',
    'Mordad',
    'Shahrivar',
    'Mehr',
    'Aban',
    'Azar',
    'Dey',
    'Bahman',
    'Esfand',
  ];

  static const _faJalaliMonths = <String>[
    'فروردین',
    'اردیبهشت',
    'خرداد',
    'تیر',
    'مرداد',
    'شهریور',
    'مهر',
    'آبان',
    'آذر',
    'دی',
    'بهمن',
    'اسفند',
  ];

  static const weekDays = <String>[
    'Saturday',
    'Sunday',
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
  ];

  static const _faWeekDays = <String>[
    'شنبه',
    'یکشنبه',
    'دوشنبه',
    'سه‌شنبه',
    'چهارشنبه',
    'پنجشنبه',
    'جمعه',
  ];

  static String monthName(int m) {
    if (m < 1 || m > 12) return '';
    return (AppLocalization.languageCode == 'fa'
        ? _faJalaliMonths
        : jalaliMonths)[m - 1];
  }

  /// Return the weekday name for a Jalali weekday (1 = Saturday, 7 = Friday).
  static String weekDayName(int weekDay) {
    if (weekDay < 1 || weekDay > 7) return '';
    return (AppLocalization.languageCode == 'fa'
        ? _faWeekDays
        : weekDays)[weekDay - 1];
  }

  /// Describe the remaining or elapsed days until expiry.
  static String expiryLabel(int days, {bool? persian}) {
    final fa = _fa(persian);
    String count(int value) => fa ? toFaDigits('$value') : '$value';

    if (days == 0) return 'Today'.tr;
    if (days == 1) return 'Tomorrow'.tr;
    if (days > 1) {
      return '{days} days left'.trArgs({'days': count(days)});
    }
    final passed = -days;
    return (passed == 1 ? '{days} day ago' : '{days} days ago').trArgs({
      'days': count(passed),
    });
  }

  /// Relative expiry for list rows: «۴۵ روز مانده» / «۲۳ روز از انقضا
  /// گذشته» — no mental date arithmetic, unlike the raw end date.
  static String relativeExpiry(int days, {bool? persian}) {
    final fa = _fa(persian);
    String count(int v) => fa ? toFaDigits('$v') : '$v';
    if (days > 1) return '{days} days left'.trArgs({'days': count(days)});
    if (days == 1) return 'Expires tomorrow'.tr;
    if (days == 0) return 'Expires today'.tr;
    if (days == -1) return 'Expired yesterday'.tr;
    return '{days} days since expiry'.trArgs({'days': count(-days)});
  }

  static String percent(double ratio, {bool? persian}) {
    final fa = _fa(persian);
    // Proper minus glyph (U+2212), same as money — a hyphen-minus
    // sat at a different height and bidi-detached from the digits.
    var body = _localize(
      _percent.format(ratio * 100),
      fa,
    ).replaceAll('-', '−');
    if (fa) {
      // Vazirmatn draws ٫ (U+066B) as a tall slash and ٪ close to the
      // Latin %, so «۳۹٫۸٪» reads as «39/8%» on the phone. A centred
      // dot decimal keeps the Persian percent visually unambiguous.
      body = body.replaceAll('٫', '·');
    }
    return fa ? '\u2066$body٪\u2069' : '$body%';
  }

  /// Short axis tick for charts: `1.5M` / `340K` in English, the compact
  /// Persian words (`۱٫۵ میلیون`) in Persian — a Latin `M` suffix inside a
  /// Persian chart reads as a stray letter, not a unit. Digits follow the
  /// Persian-digits preference either way.
  static String axisShort(double v) {
    if (AppLocalization.languageCode == 'fa') {
      return compactMoney(v, symbol: '').trim();
    }
    final String s;
    if (v >= 1000000000) {
      s = '${(v / 1000000000).toStringAsFixed(1)}B';
    } else if (v >= 1000000) {
      s = '${(v / 1000000).toStringAsFixed(1)}M';
    } else if (v >= 1000) {
      s = '${(v / 1000).toStringAsFixed(0)}K';
    } else {
      s = v.toStringAsFixed(0);
    }
    return usePersianDigits ? toFaDigits(s).replaceAll('.', '·') : s;
  }

  /// Format a clock time, e.g. 14:30.
  static String clock(DateTime dt, {bool? persian}) {
    final s = '${_two(dt.hour)}:${_two(dt.minute)}';
    return (_fa(persian)) ? toFaDigits(s) : s;
  }
}

final RegExp _dotGrouped = RegExp(r'^[1-9]\d{0,2}(\.\d{3})+$');

/// Parse Latin, Arabic, or Persian digits and separators into a number,
/// or return null when the input is not a well-formed amount.
///
/// Strict on purpose: the old parser stripped every separator, so `1,5`
/// silently became 15 and `12a34` became 1234 — a tenfold error typed into
/// a price field with no sign anything was wrong. The grammar:
///
/// * `,` groups thousands only in valid groups (`1,500`, `1,500,000`);
///   a single comma that cannot be a thousands group is a decimal comma
///   (`1,5` = 1.5, `12,34` = 12.34).
/// * `.` groups thousands when every dot is followed by exactly three
///   digits and the first group is 1–3 digits not starting with 0
///   (`350.000` = 350000, `1.250.000` = 1250000), the same rule as the
///   comma: a dot-grouped Toman price must not shrink a thousandfold.
///   `0.500`, `20.5` and `1.25` stay decimals, and `٫` is always decimal.
/// * `.` and `٫` are otherwise decimal separators (`20.5`, `۲۰٫۵`); when
///   both `.` and `,` appear, the last one is the decimal separator and the other
///   must form valid thousands groups (`1,500.25`, `1.500,25`).
/// * `٬` and spaces are thousands separators only and must form valid
///   groups (`۱٬۵۰۰`, `1 500 000`); `۱٬۵` is invalid, not 15.
/// * Anything else — letters, symbols, a second decimal separator, a
///   sign anywhere but the front — is invalid.
double? tryParseAmount(String input) {
  var s = input.trim().replaceAll('\u200c', '');
  if (s.isEmpty) return null;
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
  }
  // ٬ is unambiguously a thousands separator and ٫ unambiguously decimal;
  // keep them distinct from the ambiguous Latin comma.
  final explicitDecimal = s.contains('٫');
  s = s.replaceAll('٬', '_').replaceAll('٫', '.');
  if (!RegExp(r'^[+-]?[0-9][0-9,. _]*$|^[+-]?\.[0-9]+$').hasMatch(s)) {
    return null;
  }
  var sign = 1.0;
  if (s.startsWith('-') || s.startsWith('+')) {
    sign = s.startsWith('-') ? -1.0 : 1.0;
    s = s.substring(1);
  }

  bool validGroups(String intPart, String sep) {
    final groups = intPart.split(sep);
    if (groups.length == 1) return groups.single.isNotEmpty;
    if (groups.first.isEmpty || groups.first.length > 3) return false;
    return groups.skip(1).every((g) => g.length == 3);
  }

  // Spaces and ٬ (_) may only group thousands in the integer part.
  for (final sep in [' ', '_']) {
    if (!s.contains(sep)) continue;
    final decimalAt = s.lastIndexOf(RegExp(r'[.,]'));
    final intPart = decimalAt < 0 ? s : s.substring(0, decimalAt);
    if (!validGroups(intPart, sep)) return null;
    s = s.replaceAll(sep, '');
  }

  final commas = ','.allMatches(s).length;
  final dots = '.'.allMatches(s).length;
  String normalized;
  if (commas > 0 && dots > 0) {
    // The last separator is decimal; the other must group thousands.
    final decimalSep = s.lastIndexOf(',') > s.lastIndexOf('.') ? ',' : '.';
    final groupSep = decimalSep == ',' ? '.' : ',';
    final at = s.lastIndexOf(decimalSep);
    final intPart = s.substring(0, at);
    final fracPart = s.substring(at + 1);
    if (fracPart.isEmpty || intPart.contains(decimalSep)) return null;
    if (!validGroups(intPart, groupSep)) return null;
    normalized = '${intPart.replaceAll(groupSep, '')}.$fracPart';
  } else if (commas > 1) {
    if (!validGroups(s, ',')) return null;
    normalized = s.replaceAll(',', '');
  } else if (commas == 1) {
    final at = s.indexOf(',');
    final intPart = s.substring(0, at);
    final fracPart = s.substring(at + 1);
    if (fracPart.isEmpty) return null;
    // A valid thousands group (1,500) wins; anything else is decimal.
    // A lone leading zero (0,500) is never a thousands group.
    normalized = (fracPart.length == 3 && intPart.length <= 3 && intPart != '0')
        ? '$intPart$fracPart'
        : '$intPart.$fracPart';
  } else if (dots > 0 && !explicitDecimal && _dotGrouped.hasMatch(s)) {
    // `350.000` / `1.250.000`: many users group thousands with a dot.
    // Reading a lone `.000` group as a decimal turned 350,000 Toman into
    // 350. A dot followed by exactly three digits in valid groups (and a
    // non-zero leading group, so `0.500` stays a half) is grouping, the
    // same way `350,000` already was.
    normalized = s.replaceAll('.', '');
  } else if (dots > 1) {
    return null;
  } else {
    normalized = s;
  }
  final value = double.tryParse(normalized);
  return value == null ? null : sign * value;
}

/// Parse an amount, treating invalid input as 0. Prefer
/// [tryParseAmount] where the caller can tell the user the input is wrong
/// instead of silently recording a different amount.
double parseAmount(String input) => tryParseAmount(input) ?? 0;

/// Parse a plain decimal quantity (a data volume in GB), or null when
/// invalid. Unlike [tryParseAmount] there is no thousands grouping: in a
/// GB field `1.500` is one and a half gigabytes, not 1500 — the money
/// parser's dot-grouping rule turned a typed 1.5 GB plan into 1500 GB.
/// A single `.`, `,` or `٫` is the decimal separator; Persian/Arabic
/// digits are accepted, grouping separators are not.
double? tryParseDecimalQuantity(String input) {
  var s = input.trim().replaceAll('\u200c', '');
  if (s.isEmpty) return null;
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
  }
  if (!RegExp(r'^[+-]?([0-9]+([.,٫][0-9]+)?|[.,٫][0-9]+)$').hasMatch(s)) {
    return null;
  }
  return double.tryParse(s.replaceAll(RegExp(r'[.,٫]'), '.'));
}

/// Group a number using Persian digits when needed.
String faNumber(num value, {int decimals = 0}) =>
    Fmt.number(value, decimals: decimals, persian: true);

/// Group a number for an amount field, in the UI's digits: Persian UI
/// shows «۷۲۰٬۰۰۰», never Latin «720,000». [tryParseAmount] reads both
/// back, so every AmountField initial value and regroup follows this.
String groupedNumber(num value, {int decimals = 0}) =>
    Fmt.number(value, decimals: decimals);

/// Format a phone number, e.g. 0912 123 4567.
String formatPhone(String value, {bool persian = false}) {
  final s = value.trim();
  if (s.isEmpty) return '';
  final out = s.replaceAllMapped(
    RegExp(r'(\d{4})(\d{3})(\d{4})$'),
    (m) => '${m[1]} ${m[2]} ${m[3]}',
  );
  return persian ? Fmt.toFaDigits(out) : out;
}
