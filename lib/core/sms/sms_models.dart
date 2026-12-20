import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../localization.dart';

// ============================================================
//  Models for bank SMS messages.
//  Platform-independent and testable without Flutter.
// ============================================================

/// Compact, stable key for persisting SMS review state without storing the
/// full message text in Hive keys.
String smsKeyDigest(String rawKey) =>
    'v2:${sha256.convert(utf8.encode(rawKey))}';

/// Outcome of handing a pasted bank message to the review queue.
///
/// These are the outcomes when a user pastes one message into the review
/// page: queued, already there, or not a transaction at all. Inbox sync uses
/// a count because unrelated and unrecognized messages are simply ignored.
enum SmsImportResult { added, duplicate, notRecognized }

// Direction of money movement in an SMS.
enum SmsDirection {
  deposit, // Money credited to our account.
  withdraw, // Withdrawal, purchase, or payment from our account.
  unknown;

  String get label => switch (this) {
    SmsDirection.deposit => 'Deposit',
    SmsDirection.withdraw => 'Withdrawal / purchase',
    SmsDirection.unknown => 'Unknown',
  }.tr;
}

/// A raw SMS message read from the device (Android).
class SmsMessage {
  final String id;
  final String address; // Sender ID (for example, BANKMELAT) or phone number.
  final String body;
  final DateTime date;

  SmsMessage({
    required this.id,
    required this.address,
    required this.body,
    required this.date,
  });

  /// Unique key used to identify duplicate messages.
  ///
  /// Important: this key is based on message content, not its SMS ID,
  /// because a message may be received twice (once from the receiver and once from the inbox)
  /// with different IDs.
  // Computed once: sync/dedupe paths read the key many times per
  // message, and each read used to re-run SHA-256 over the body.
  late final String key = smsKeyDigest(
    '${address.trim()}|${date.millisecondsSinceEpoch ~/ 60000}|$body',
  );

  factory SmsMessage.fromMap(Map<dynamic, dynamic> map) => SmsMessage(
    id: '${map['id'] ?? ''}',
    address: '${map['address'] ?? ''}',
    body: '${map['body'] ?? ''}',
    date: DateTime.fromMillisecondsSinceEpoch(
      (map['date'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
    ),
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'address': address,
    'body': body,
    'date': date.millisecondsSinceEpoch,
  };
}

/// A locally stored record of an SMS that the user reviewed.
/// History stays out of the app's explicit JSON export/restore format.
class SmsHistoryEntry {
  static const String approvedStatus = 'approved';
  static const String rejectedStatus = 'rejected';

  /// Set automatically when a message was collapsed as a repeat of another
  /// message describing the same bank event (same reference, same balance or
  /// identical text). Shown with the rejected messages and restorable, but
  /// kept distinct so the user can tell it was not their own rejection.
  static const String duplicateStatus = 'duplicate';

  final String key;
  final SmsMessage message;
  final String status;
  final String? bankName;
  final double amount;
  final String currency;
  final SmsDirection direction;
  final DateTime reviewedAt;
  final String? transactionId;

  const SmsHistoryEntry({
    required this.key,
    required this.message,
    required this.status,
    this.bankName,
    this.amount = 0,
    this.currency = 'IRT',
    this.direction = SmsDirection.unknown,
    required this.reviewedAt,
    this.transactionId,
  });

  bool get wasRecorded => status == approvedStatus;
  bool get wasRejected =>
      status == rejectedStatus || status == duplicateStatus;

  /// Collapsed automatically as a duplicate, not rejected by the user.
  bool get wasDuplicate => status == duplicateStatus;

  Map<String, dynamic> toMap() => {
    'key': key,
    'status': status,
    'message': message.toMap(),
    'bankName': bankName,
    'amount': amount,
    'currency': currency,
    'direction': direction.name,
    'at': reviewedAt.millisecondsSinceEpoch,
    'transactionId': transactionId,
  };

  factory SmsHistoryEntry.fromMap(Map map) {
    final rawMessage = map['message'];
    if (rawMessage is! Map) {
      throw const FormatException('SMS review record has no message.');
    }
    final directionName = '${map['direction'] ?? SmsDirection.unknown.name}';
    return SmsHistoryEntry(
      key: '${map['key'] ?? ''}',
      status: '${map['status'] ?? ''}',
      message: SmsMessage.fromMap(Map<dynamic, dynamic>.from(rawMessage)),
      bankName: map['bankName'] as String?,
      amount: (map['amount'] as num?)?.toDouble() ?? 0,
      currency: '${map['currency'] ?? 'IRT'}',
      direction: SmsDirection.values.firstWhere(
        (value) => value.name == directionName,
        orElse: () => SmsDirection.unknown,
      ),
      reviewedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['at'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      ),
      transactionId: map['transactionId'] as String?,
    );
  }
}

/// Result of parsing an SMS message.
class ParsedSms {
  final SmsMessage message;

  /// Bank name, if identified.
  final String? bankName;

  /// Amount in Tomans (converted if the SMS used Rials).
  final double amount;

  /// Currency of the amount (usually IRT).
  final String currency;

  final SmsDirection direction;

  /// Masked card number (for example, 6104********1234).
  final String? cardMask;

  /// Card digits used to match the message to a customer.
  final String cardDigits;

  /// Balance reported in the SMS (in Tomans).
  final double? balance;

  /// Tracking or reference number, if present.
  final String? reference;

  /// Is the parsing result sufficiently reliable?
  final bool confident;

  /// Short explanation of how the message was interpreted.
  final String note;

  /// How the amount's unit was determined: 'rial' / 'toman' / 'usd' /
  /// 'eur' when the SMS states it; 'rial?' / 'toman?' when taken from the
  /// bank rule's default; 'unknown?' when neither the SMS nor a rule says.
  /// A trailing `?` means the unit was assumed and the user should confirm.
  final String amountUnit;

  /// False when the bank was recognized only from words in the body and the
  /// sender is a personal mobile number — the shape of a fake bank SMS.
  /// Such a message is never [confident] and never auto-matched to a
  /// customer, and the review UI warns about it.
  final bool senderTrusted;

  /// The user restored this message from the duplicates; it is never
  /// collapsed into another message again.
  final bool restored;

  /// The user pasted this message instead of the app reading it from the
  /// inbox. Unlike an inbox message, it may be recorded without a matched
  /// bank rule: pasting it and pressing record is an explicit decision by
  /// the user, not a guess by the parser.
  final bool manual;

  ParsedSms({
    required this.message,
    this.bankName,
    this.amount = 0,
    this.currency = 'IRT',
    this.direction = SmsDirection.unknown,
    this.cardMask,
    this.cardDigits = '',
    this.balance,
    this.reference,
    this.confident = false,
    this.note = '',
    this.manual = false,
    this.amountUnit = '',
    this.senderTrusted = true,
    this.restored = false,
  });

  /// The amount's unit was assumed, not stated in the SMS.
  bool get unitAssumed => amountUnit.endsWith('?');

  /// The same result with flags changed.
  ParsedSms copyWith({bool? manual, bool? restored}) => ParsedSms(
    message: message,
    bankName: bankName,
    amount: amount,
    currency: currency,
    direction: direction,
    cardMask: cardMask,
    cardDigits: cardDigits,
    balance: balance,
    reference: reference,
    confident: confident,
    note: note,
    manual: manual ?? this.manual,
    amountUnit: amountUnit,
    senderTrusted: senderTrusted,
    restored: restored ?? this.restored,
  );

  /// The same result, marked as a message the user pasted.
  ParsedSms asManual() => copyWith(manual: true);

  String get key => message.key;

  /// Whether this is a recognized bank/payment-provider transaction that can
  /// appear in the review queue. Merely containing a payment keyword and amount
  /// is not enough: a built-in or user-defined sender/body rule must match.
  bool get isTransaction =>
      bankName != null && amount > 0 && direction != SmsDirection.unknown;

  /// Message has transaction-like direction and amount but no active rule.
  bool get isPotentialUnrecognizedTransaction =>
      bankName == null && amount > 0 && direction != SmsDirection.unknown;

  /// Suggested transaction type for the ledger.
  /// Deposit → customer receipt or income; withdrawal → expense.
  String get suggestedKindLabel => switch (direction) {
    SmsDirection.deposit => 'Receive from customer',
    SmsDirection.withdraw => 'Expense',
    SmsDirection.unknown => 'Unknown',
  }.tr;
}
