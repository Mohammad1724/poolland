import 'jalali_utils.dart';

/// CSV writing for spreadsheet exports.
///
/// Three rules the old inline writer broke:
///
/// * **Amounts are plain numbers** — no thousands grouping, `.` decimal
///   separator — so a spreadsheet reads them as numbers it can sum, not
///   as quoted text like `"1,500,000"`.
/// * **Formula injection is neutralized**: a cell whose text starts with
///   `=`, `+`, `-`, `@`, `|` or `%` (after any leading whitespace or
///   tab/CR) is prefixed with an apostrophe, so a customer named
///   `=cmd|...` or a note starting with `+` cannot execute as a formula
///   when the file is opened. Genuine numbers (including negative
///   balances) are exempt and stay numeric.
/// * **File names are filesystem-safe**: Jalali dates are written with
///   dashes, never the slashes of the display format, and the name says
///   which period and scope it covers.
abstract final class CsvExport {
  static final RegExp _plainNumber = RegExp(r'^-?[0-9]+(\.[0-9]+)?$');

  /// Format an amount as a spreadsheet number with exactly [decimals]
  /// fraction digits and no grouping. Negative zero becomes plain zero.
  static String plainAmount(num value, {int decimals = 0}) {
    final s = value.toStringAsFixed(decimals);
    return s.startsWith('-') && double.parse(s) == 0 ? s.substring(1) : s;
  }

  /// Format an exchange rate as a plain number, trimming trailing zeros
  /// (rates like 0.0000077 must not collapse to 0).
  static String plainRate(num value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    var s = value.toStringAsFixed(10);
    while (s.endsWith('0')) {
      s = s.substring(0, s.length - 1);
    }
    return s.endsWith('.') ? s.substring(0, s.length - 1) : s;
  }

  static String fromRows(List<List<String>> rows) {
    // BOM so spreadsheet apps display Unicode (Persian) text correctly.
    final sb = StringBuffer('\uFEFF');
    for (final row in rows) {
      sb.write(row.map(_escape).join(','));
      sb.write('\r\n');
    }
    return sb.toString();
  }

  static String _escape(String v) {
    var s = v;
    if (!_plainNumber.hasMatch(s.trim())) {
      final lead = s.replaceFirst(RegExp(r'^[\s\uFEFF]+'), '');
      if (lead.isNotEmpty && '=+-@|%'.contains(lead[0])) {
        s = "'$s";
      }
    }
    final needsQuote =
        s.contains(',') ||
        s.contains('"') ||
        s.contains('\n') ||
        s.contains('\r') ||
        s != s.trim();
    final quoted = s.replaceAll('"', '""');
    return needsQuote ? '"$quoted"' : quoted;
  }

  /// `1405-09-22` — the display format's slashes would be path separators
  /// in a file name.
  static String fileDate(DateTime d) => J.d(d, persian: false, sep: '-');

  static String transactionsFileName({
    required DateTime from,
    required DateTime to,
    required String scope,
  }) => 'transactions-${fileDate(from)}_${fileDate(to)}-$scope.csv';

  static String customersFileName({required DateTime on}) =>
      'customers-${fileDate(on)}.csv';

  /// Make a user-entered name safe to embed in a file name: path
  /// separators and other filesystem-hostile characters become dashes.
  static String safeFileComponent(String name) {
    final cleaned = name
        .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), '-')
        .trim()
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return cleaned.isEmpty ? 'customer' : cleaned;
  }

  static String reportFileName({
    required DateTime from,
    required DateTime to,
    required String scope,
  }) => 'report-${fileDate(from)}_${fileDate(to)}-$scope.pdf';
}
