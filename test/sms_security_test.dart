import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/sms/bank_rules.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';

/// Regression tests for the SMS parsing / spoofing review findings.
void main() {
  final now = DateTime(2026, 10, 4, 14, 30);

  ParsedSms p(String body, {String address = 'BANKMELAT'}) => SmsParser.parse(
    SmsMessage(id: '1', address: address, body: body, date: now),
  );

  group('Number tokenizing (finding 3)', () {
    test('a date after the amount on the same line is not glued on', () {
      final r = p('بانک ملت\nمبلغ 2,000,000 1403/09/28');
      expect(r.amount, 200000);
    });

    test('a time after the amount does not drop the amount', () {
      final r = p('بانک ملت\nبرداشت 250,000 12:30');
      expect(r.amount, 25000);
      expect(r.direction, SmsDirection.withdraw);
      expect(r.isTransaction, isTrue);
    });

    test('space-grouped thousands still parse', () {
      expect(p('واریز مبلغ 1 500 000 ریال').amount, 150000);
    });

    test('the مبلغ path skips an excluded (date) number', () {
      final r = p('بانک ملت\nمبلغ 1403/09/28\nواریز 500,000 ریال');
      expect(r.amount, 50000);
    });
  });

  group('Arabic comma (finding 6)', () {
    test('، is a thousands separator, as in the native receiver', () {
      final r = p('بانک ملت\nواریز 1،500،000 ریال');
      expect(r.amount, 150000);
    });

    test('a Persian comma between words is untouched', () {
      expect(SmsParser.normalize('مشتری گرامی، سلام'), 'مشتری گرامی، سلام');
    });
  });

  group('Balance/reference label window (finding 7)', () {
    test('a balance line before the amount line keeps the amount', () {
      final r = p('بانک ملت\nمانده 12,000,000\nواریز 500,000');
      expect(r.amount, 50000);
      expect(r.direction, SmsDirection.deposit);
      expect(r.balance, 1200000);
    });

    test('a labelled balance is still never the amount', () {
      final r = p('موجودی حساب شما 5,000,000 ریال است');
      expect(r.isTransaction, isFalse);
    });
  });

  group('Signs vs card masks (finding 8)', () {
    test('a dashed card mask is not a −1234 withdrawal', () {
      final r = p(
        'بانک صادرات\nکارت 6037-69**-****-1234\nواریز 500,000 ریال',
        address: 'BSI',
      );
      expect(r.direction, SmsDirection.deposit);
      expect(r.amount, 50000);
    });

    test('real signed amounts still decide the direction', () {
      expect(
        p('بانک ملی\nانتقال:4,000,000+\nحساب:*****').direction,
        SmsDirection.deposit,
      );
      expect(
        p('10.10001439.1\n-6,971,948\n11/19_17:01', address: 'ResalatBank')
            .direction,
        SmsDirection.withdraw,
      );
    });
  });

  group('Refunds and incoming transfers (finding 9)', () {
    test('a purchase refund is a deposit', () {
      final r = p('بانک ملت\nبرگشت خرید 300,000 ریال');
      expect(r.direction, SmsDirection.deposit);
      expect(r.amount, 30000);
    });

    test('an incoming حواله is a deposit', () {
      expect(
        p('حواله پایا مبلغ 2,000,000 ریال به حساب شما واریز شد').direction,
        SmsDirection.deposit,
      );
    });

    test('a transfer to your card is a deposit', () {
      expect(
        p('انتقال وجه مبلغ 1,000,000 ریال از کارت 6037********1111 به کارت شما')
            .direction,
        SmsDirection.deposit,
      );
    });
  });

  group('OTP / footer keywords (finding 10)', () {
    test('a security footer does not discard a real transaction', () {
      final r = p('بانک ملت\nواریز 1,000,000 ریال\nرمز خود را به کسی ندهید');
      expect(r.isTransaction, isTrue);
      expect(r.amount, 100000);
    });

    test('a login/marketing footer does not discard a transaction', () {
      final r = p(
        'بانک ملت\nبرداشت 2,000,000 ریال\n'
        'جهت ورود به همراه بانک و شرکت در قرعه کشی کلیک کنید',
      );
      expect(r.isTransaction, isTrue);
    });

    test('a real OTP with an amount is still ignored', () {
      final r = p('خرید مبلغ 500,000 ریال\nرمز پویا: 482913');
      expect(r.isTransaction, isFalse);
    });

    test('a bare keyword without transaction evidence is ignored', () {
      expect(p('رمز اینترنتی شما تغییر کرد').isTransaction, isFalse);
    });
  });

  group('Unitless amounts (finding 11)', () {
    test('no unit and no rule is flagged, not silently toman', () {
      final r = SmsParser.parse(
        SmsMessage(id: 'x', address: '', body: 'واریز 250,000', date: now),
      );
      expect(r.amountUnit, 'unknown?');
      expect(r.unitAssumed, isTrue);
      expect(r.amount, 25000, reason: 'assumed Rials like custom rules');
      expect(r.note, isNotEmpty);
    });

    test('a toman-default custom rule is flagged too', () {
      final r = SmsParser.parse(
        SmsMessage(id: 'x', address: 'MYBANK', body: 'واریز 250,000', date: now),
        extraRules: const [
          BankRule(
            id: 'my',
            bankName: 'My',
            senderHints: ['MYBANK'],
            defaultUnit: AmountUnit.toman,
          ),
        ],
      );
      expect(r.amount, 250000);
      expect(r.amountUnit, 'toman?');
    });

    test('a stated unit is not flagged', () {
      expect(p('واریز مبلغ 250,000 ریال').unitAssumed, isFalse);
    });
  });

  group('Fake bank SMS from a personal number (finding 2)', () {
    const fake = 'بانک ملت\nواریز 50,000,000 ریال\nمانده 61,000,000';

    test('body-only bank match from 09… is never confident', () {
      for (final sender in ['+989121234567', '09121234567', '989121234567']) {
        final r = p(fake, address: sender);
        expect(r.bankName, 'Mellat Bank');
        expect(r.senderTrusted, isFalse, reason: sender);
        expect(r.confident, isFalse, reason: sender);
      }
    });

    test('the same text from the bank sender is confident', () {
      final r = p(fake);
      expect(r.senderTrusted, isTrue);
      expect(r.confident, isTrue);
    });

    test('a bank short code with a body hint stays trusted', () {
      final r = p('بانک سامان\nواریز مبلغ 50,000 ریال', address: '982000');
      expect(r.senderTrusted, isTrue);
      expect(r.confident, isTrue);
    });

    test('an untrusted message is never auto-matched to a customer', () {
      final r = p(
        'بانک ملت\nواریز 1,000,000 ریال\nکارت 6104********1234',
        address: '09121234567',
      );
      expect(SmsParser.matchesIdentifiers(r, ['1234']), isTrue);
      expect(r.senderTrusted, isFalse);
    });

    test('looksLikePersonalNumber', () {
      expect(SmsParser.looksLikePersonalNumber('0912 123 4567'), isTrue);
      expect(SmsParser.looksLikePersonalNumber('+98 912-123-4567'), isTrue);
      expect(SmsParser.looksLikePersonalNumber('BANKMELAT'), isFalse);
      expect(SmsParser.looksLikePersonalNumber('30001234'), isFalse);
      expect(SmsParser.looksLikePersonalNumber('02100000000'), isFalse);
    });
  });

  group('Sender hints (finding 20)', () {
    test('short hints only match the sender id itself, not a substring', () {
      expect(SmsParser.senderMatchesHint('BSI', 'BSI'), isTrue);
      expect(SmsParser.senderMatchesHint('BSI-BANK', 'BSI'), isTrue);
      expect(SmsParser.senderMatchesHint('ABSINTHE', 'BSI'), isFalse);
      expect(SmsParser.senderMatchesHint('BLUESHOP', 'BLU'), isFalse);
      expect(SmsParser.senderMatchesHint('KASINA', 'SINA'), isFalse);
      expect(SmsParser.senderMatchesHint('SINABANK', 'SINA'), isTrue);
      expect(SmsParser.senderMatchesHint('BANK SHAHR', 'SHAHR'), isTrue);
      expect(SmsParser.senderMatchesHint('BANKMELLAT', 'MELLAT'), isTrue);
      expect(SmsParser.senderMatchesHint('+98100010000', '100010000'), isTrue);
    });

    test('full phone-shaped senders match exactly in every form', () {
      // Blu's allowlisted number: +98, domestic and bare forms are the
      // same sender; a longer or different number never matches.
      for (final sender in [
        '+989999987641',
        '989999987641',
        '09999987641',
        '9999987641',
        '+98 999-998-7641',
      ]) {
        expect(
          SmsParser.senderMatchesHint(sender, '989999987641'),
          isTrue,
          reason: sender,
        );
      }
      for (final sender in [
        '+989999987642',
        '+9899999876410',
        '099999876410',
        '+989121234567',
      ]) {
        expect(
          SmsParser.senderMatchesHint(sender, '989999987641'),
          isFalse,
          reason: sender,
        );
      }
    });
  });

  group('Customer matching (finding 4)', () {
    ParsedSms noCard(String body) => p(body);

    test('last-4 never matches inside the amount', () {
      final r = noCard('بانک ملت\nواریز 1,234,000 ریال');
      expect(SmsParser.matchesIdentifiers(r, ['1234']), isFalse);
    });

    test('last-4 never matches inside the date or balance', () {
      final r = noCard(
        'بانک ملت\nواریز 500,000 ریال\nمانده 12,341,234\n1403/12/34',
      );
      expect(SmsParser.matchesIdentifiers(r, ['1234']), isFalse);
    });

    test('a BIN-only identifier does not match every card of the bank', () {
      final r = noCard('واریز مبلغ 1,000,000 ریال\nکارت 6037********5678');
      expect(SmsParser.matchesIdentifiers(r, ['6037']), isFalse);
      expect(SmsParser.matchesIdentifiers(r, ['5678']), isTrue);
      expect(
        SmsParser.matchesIdentifiers(r, ['6037991234565678']),
        isTrue,
        reason: 'a full card number agreeing with the mask',
      );
    });

    test('a labelled card/account number matches', () {
      final r = noCard('واریز 500,000 ریال از حساب 0123456789');
      expect(SmsParser.matchesIdentifiers(r, ['0123456789']), isTrue);
      expect(SmsParser.matchesIdentifiers(r, ['6789']), isTrue);
      expect(SmsParser.matchesIdentifiers(r, ['9999']), isFalse);
    });

    test('dashed card mask matches only its visible digits', () {
      final r = noCard('کارت 6037-69**-****-1234\nواریز 500,000 ریال');
      expect(SmsParser.matchesIdentifiers(r, ['1234']), isTrue);
      expect(SmsParser.matchesIdentifiers(r, ['6037']), isFalse);
    });
  });

  group('Duplicate discriminators', () {
    test('reference and balance are read as digits', () {
      final d = SmsParser.discriminatorsOf(
        'واریز 500,000 ریال\nمانده: 1,200,000\nپیگیری ۱۲۳۴۵۶',
      );
      expect(d.reference, '123456');
      expect(d.balance, '1200000');
    });
  });

  group('Native hardening (findings 5, 12, 21)', () {
    final activity = File(
      'android/app/src/main/kotlin/com/poolland/app/MainActivity.kt',
    ).readAsStringSync();
    final receiver = File(
      'android/app/src/main/kotlin/com/poolland/app/SmsReceivedReceiver.kt',
    ).readAsStringSync();
    final contract = File(
      'android/app/src/main/kotlin/com/poolland/app/SmsArrivalContract.kt',
    ).readAsStringSync();

    test('the exported activity never takes an SMS payload from an intent',
        () {
      expect(contract, isNot(contains('EXTRA_BODY')));
      expect(contract, isNot(contains('EXTRA_ADDRESS')));
      expect(contract, contains('EXTRA_TOKEN'));
      expect(activity, contains('SmsArrivalPayloads.load('));
      expect(receiver, contains('SmsArrivalPayloads.store('));
    });

    test('notification PendingIntents never overwrite each other', () {
      expect(receiver, isNot(contains('FLAG_UPDATE_CURRENT')));
      expect(receiver, contains('nextRequestCode'));
    });

    test('the receiver keys the SMS like the inbox does', () {
      // Untrimmed body and the device receive time (the provider's `date`).
      expect(receiver, isNot(contains('}.trim()')));
      expect(receiver, isNot(contains('timestampMillis')));
    });

    test('inbox sync is filtered to bank rules and reports truncation', () {
      expect(activity, contains('matchesBankRule'));
      expect(activity, contains('"truncated"'));
    });
  });
}
