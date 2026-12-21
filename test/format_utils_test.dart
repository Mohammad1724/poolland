import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';

/// Formatting must stay byte-for-byte identical to the pre-cache behaviour;
/// [Fmt] now reuses `NumberFormat` instances instead of building one per call.
void main() {
  setUp(() {
    AppLocalization.languageCode = 'en';
  });

  group('Fmt.number', () {
    test('groups thousands with Latin digits', () {
      expect(Fmt.number(1234567), '1,234,567');
      expect(Fmt.number(999), '999');
      expect(Fmt.number(1000), '1,000');
    });

    test('keeps the requested number of decimals', () {
      expect(Fmt.number(1234.5, decimals: 2), '1,234.50');
      expect(Fmt.number(0.5, decimals: 1), '0.5');
      expect(Fmt.number(10, decimals: 3), '10.000');
    });

    test('repeated calls with the same decimals agree', () {
      // Exercises the cached format for a decimal count more than once.
      for (var i = 0; i < 5; i++) {
        expect(Fmt.number(1234.5, decimals: 2), '1,234.50');
      }
      expect(Fmt.number(1234.5, decimals: 2), Fmt.number(1234.5, decimals: 2));
    });

    test('uses Persian digits and separators when asked', () {
      expect(Fmt.number(1234567, persian: true), '۱٬۲۳۴٬۵۶۷');
      // Persian grouping is U+066C, never a Latin comma.
      expect(Fmt.money(380000, persian: true), contains('۳۸۰٬۰۰۰'));
      expect(Fmt.money(380000, persian: true), isNot(contains(',')));
      AppLocalization.languageCode = 'fa';
      expect(groupedNumber(380000), '۳۸۰٬۰۰۰');
      expect(Fmt.number(1234.5, decimals: 2, persian: true), '۱٬۲۳۴٫۵۰');
    });
  });

  group('Fmt.normalizeDigits', () {
    test('converts Persian and Arabic-Indic phone digits to Latin', () {
      expect(Fmt.normalizeDigits('۰۹۱۲٣٤٥'), '0912345');
      expect(Fmt.normalizeDigits('text 123'), 'text 123');
    });
  });

  group('Fmt.money', () {
    test('appends the currency symbol', () {
      expect(Fmt.money(1500000), '1,500,000 Toman');
      expect(Fmt.money(1234.5, symbol: r'$', decimals: 2), r'1,234.50 $');
    });

    test('can omit the symbol and add a sign', () {
      expect(Fmt.money(5000, withSymbol: false), '5,000');
      expect(Fmt.money(-5000, withSymbol: false, sign: true), '−5,000');
      expect(Fmt.money(5000, withSymbol: false, sign: true), '+5,000');
    });

    test('rounds to whole units for zero-decimal currencies', () {
      expect(Fmt.money(1500.4, withSymbol: false), '1,500');
      expect(Fmt.money(1500.6, withSymbol: false), '1,501');
    });

    test('formats decimals for non-base currencies', () {
      expect(Fmt.number(20, decimals: 2), '20.00');
      expect(Fmt.money(20, symbol: 'USDT', decimals: 2), '20.00 USDT');
    });
  });

  group('Fmt.compactMoney', () {
    test('switches between the billion, million, thousand, and plain ranges', () {
      expect(Fmt.compactMoney(2500000000), '2.5 billion Toman');
      expect(Fmt.compactMoney(2500000), '2.5 million Toman');
      expect(Fmt.compactMoney(340000), '340 thousand Toman');
      expect(Fmt.compactMoney(950), '950 Toman');
    });

    test('keeps the negative sign', () {
      expect(Fmt.compactMoney(-2500000), '−2.5 million Toman');
    });

    test('Persian decimal is a middle dot, not a slash-like ٫', () {
      final s = Fmt.compactMoney(12880000, symbol: 'تومان', persian: true);
      expect(s, contains('۱۲·۸۸'));
      expect(s, isNot(contains('٫')));
    });

    test('Persian compact number is LTR-isolated, unit after it', () {
      // On the phone «۱۳·۰۷ میلیون» rendered «۱۳۰·۷» and «۱·۰۴»
      // rendered «۱۰·۴»: the dot migrated inside the fraction. The
      // number must carry its own LTR isolate wherever it is used.
      AppLocalization.languageCode = 'fa';
      expect(
        Fmt.compactMoney(13070000, symbol: '', persian: true),
        '\u2067\u2066۱۳·۰۷\u2069 میلیون\u2069',
      );
      expect(
        Fmt.compactMoney(1040000, symbol: '', persian: true),
        '\u2067\u2066۱·۰۴\u2069 میلیون\u2069',
      );
      expect(
        Fmt.compactMoney(-13070000, symbol: 'تومان', persian: true),
        '\u2067\u2066−۱۳·۰۷\u2069 میلیون تومان\u2069',
      );
    });

    testWidgets('compact decimal renders in logical order in RTL', (
      tester,
    ) async {
      AppLocalization.languageCode = 'fa';
      final text = Fmt.compactMoney(13070000, symbol: '', persian: true);
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(body: Center(child: Text(text))),
          ),
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byType(RichText),
      );
      double leftOf(String ch) {
        final at = text.indexOf(ch);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: at, extentOffset: at + 1),
        );
        return boxes.first.left;
      }

      // Reading the number left-to-right: ۱ then ۳ then dot then ۰
      // then ۷ — the fraction never jumps ahead of the dot.
      expect(leftOf('۱'), lessThan(leftOf('۳')));
      expect(leftOf('۳'), lessThan(leftOf('·')));
      expect(leftOf('·'), lessThan(leftOf('۰')));
      expect(leftOf('۰'), lessThan(leftOf('۷')));
    });
  });

  group('Fmt.percent', () {
    test('renders one decimal place', () {
      expect(Fmt.percent(0.1234), '12.3%');
      expect(Fmt.percent(0.5), '50%');
      expect(Fmt.percent(0.1234, persian: true), '\u2066۱۲·۳٪\u2069');
    });

    test('negative percent uses the proper minus glyph', () {
      expect(Fmt.percent(-0.1234), '−12.3%');
      expect(Fmt.percent(-0.1234), isNot(contains('-')));
    });
  });

  group('parseAmount', () {
    test('reads Latin, Persian, and grouped input', () {
      expect(parseAmount('1500000'), 1500000);
      expect(parseAmount('1,500,000'), 1500000);
      expect(parseAmount('۱٬۵۰۰٬۰۰۰'), 1500000);
      expect(parseAmount('20.5'), 20.5);
      expect(parseAmount('۲۰٫۵'), 20.5);
      expect(parseAmount('1 500 000'), 1500000);
      expect(parseAmount('1,500.25'), 1500.25);
      expect(parseAmount(''), 0);
    });

    test('a decimal comma is not silently multiplied by ten', () {
      expect(parseAmount('1,5'), 1.5);
      expect(parseAmount('12,34'), 12.34);
      expect(parseAmount('1,500'), 1500); // valid thousands group
    });

    test('malformed input is invalid, not stripped into a number', () {
      for (final bad in [
        '12a34',
        '1.2.3',
        '1,50,000',
        '۱٬۵',
        '1 5',
        '--5',
        '5-3',
        'abc',
        ',5',
        '1,',
      ]) {
        expect(tryParseAmount(bad), isNull, reason: bad);
        expect(parseAmount(bad), 0, reason: bad);
      }
    });
  });


  group('Fmt.persianDigits preference', () {
    tearDown(() => Fmt.persianDigits = false);

    test('display helpers follow the global preference', () {
      final dt = DateTime(2026, 3, 4, 5, 6);
      // Default: Latin digits everywhere.
      expect(Fmt.date(1404, 12, 13), '1404/12/13');
      expect(Fmt.clock(dt), '05:06');
      expect(Fmt.percent(0.25), '25%');
      expect(Fmt.number(1500), '1,500');

      // Flipping the setting (as Money.sync does) localizes every display
      // helper that does not pin persian explicitly.
      Fmt.persianDigits = true;
      expect(Fmt.date(1404, 12, 13), '۱۴۰۴/۱۲/۱۳');
      expect(Fmt.clock(dt), '۰۵:۰۶');
      expect(Fmt.percent(0.25), '\u2066۲۵٪\u2069');
      expect(Fmt.number(1500), '۱٬۵۰۰'); // _localize uses the Arabic thousands separator

      // Explicit overrides still win (CSV/export paths stay Latin).
      expect(Fmt.date(1404, 12, 13, persian: false), '1404/12/13');
      expect(Fmt.number(1500, persian: false), '1,500');
    });

    test('Persian UI forces Persian digits even if toggle stored off', () {
      AppLocalization.languageCode = 'fa';
      Fmt.persianDigits = false;
      expect(Fmt.number(1500), '۱٬۵۰۰');
      expect(Fmt.date(1405, 9, 8), '۱۴۰۵/۰۹/۰۸');
      expect(Fmt.percent(0.5), '\u2066۵۰٪\u2069');
      expect(Fmt.axisShort(40000000), contains('۴۰'));
      // Sign stays glued to the number; zero never shows +0.
      expect(Fmt.money(-12243912, symbol: 'تومان'),
          '\u2067\u2066−۱۲٬۲۴۳٬۹۱۲\u2069 تومان\u2069');
      expect(Fmt.money(0, symbol: 'تومان', sign: true), '\u2067۰ تومان\u2069');
      expect(Fmt.money(5000, symbol: 'تومان', sign: true),
          '\u2067\u2066+۵٬۰۰۰\u2069 تومان\u2069');
    });

    test('Jalali display helpers follow the same preference', () {
      Fmt.persianDigits = true;
      final j = J.of(DateTime(2026, 3, 21));
      expect(J.d(DateTime(2026, 3, 21)), Fmt.toFaDigits(
        '${j.year}/${'${j.month}'.padLeft(2, '0')}/${'${j.day}'.padLeft(2, '0')}',
      ));
      expect(RegExp(r'[۰-۹]').hasMatch(J.dLong(DateTime(2026, 3, 21))), isTrue);
      Fmt.persianDigits = false;
      expect(RegExp(r'[۰-۹]').hasMatch(J.d(DateTime(2026, 3, 21))), isFalse);
    });
  });
}
