import 'record_sales.dart' show normalizeRecordSaleUsername;

/// Persian-aware text helpers for search and alphabetical sorting.
class PersianText {
  PersianText._();

  /// Folds [value] for a contains() search: the record-sales normaliser
  /// (lowercase, Arabic ي/ك/ة → Persian ی/ک/ه, Persian/Arabic digits →
  /// Latin, no tatweel or vowel marks, collapsed whitespace), with the
  /// zero-width non-joiner removed first so «می‌خواهم» and «میخواهم» match.
  /// Names typed on an Arabic keyboard or copied from an SMS used to miss.
  static String fold(String value) =>
      normalizeRecordSaleUsername(value.replaceAll('\u200c', ''));

  /// Persian alphabetical order. Plain `compareTo` sorts by code point,
  /// which puts پ چ ژ گ (U+067E, U+0686, U+0698, U+06AF) after ی.
  static const String alphabet = 'آابپتثجچحخدذرزژسشصضطظعغفقکگلمنوهی';

  static final Map<int, int> _rank = {
    for (var i = 0; i < alphabet.length; i++) alphabet.codeUnitAt(i): i,
  };

  /// Collation key of one code unit: Persian letters keep their alphabet
  /// order, slotted in at alef's code point; everything else (digits,
  /// Latin, other scripts) keeps its code point order around them.
  static int _key(int unit) {
    final rank = _rank[unit];
    if (rank != null) return 0x0627 * 64 + rank;
    return unit * 64;
  }

  /// Compares two names in Persian alphabetical order, ignoring case and
  /// Arabic/Persian letter variants; ties fall back to the raw strings.
  static int compare(String a, String b) =>
      compareFolded(fold(a), fold(b), a, b);

  /// [compare] for names already passed through [fold], so a sort can fold
  /// each name once instead of on every comparison.
  static int compareFolded(String fa, String fb, String a, String b) {
    final n = fa.length < fb.length ? fa.length : fb.length;
    for (var i = 0; i < n; i++) {
      final ka = _key(fa.codeUnitAt(i)), kb = _key(fb.codeUnitAt(i));
      if (ka != kb) return ka.compareTo(kb);
    }
    if (fa.length != fb.length) return fa.length.compareTo(fb.length);
    return a.compareTo(b);
  }
}
