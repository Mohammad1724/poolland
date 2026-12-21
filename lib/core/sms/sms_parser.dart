import '../localization.dart';
import 'bank_rules.dart';
import 'sms_models.dart';

/// ============================================================
///  Bank SMS parsing engine (pure function, easy to test).
///
///  Responsibilities:
///   1. Normalize text (Arabic/Persian digits, spacing, and character variants).
///   2. Filter non-financial messages (one-time passwords, codes, notifications, etc.).
///   3. Identify the bank from the sender or message body.
///   4. Detect direction: deposit or withdrawal.
///   5. Extract the amount and convert Rials to Tomans.
///   6. Extract card number, balance, and reference number.
/// ============================================================
class SmsParser {
  SmsParser._();

  // ---------------------------------------------------------
  // Vocabulary
  // ---------------------------------------------------------

  /// Phrases that always mark a non-transaction notice (login alerts,
  /// account blocks, future-fee warnings). These are not generic security
  /// footers, so they are safe to match as substrings.
  static const List<String> hardIgnoreKeywords = <String>[
    'مسدود گردید',
    'مسدود شد',
    'حساب شما مسدود',
    'کارت شما مسدود',
    'احراز هویت',
    'وارد همراه بانک',
    'وارد اینترنت بانک',
    'کسر خواهد گردید',
    'کسر خواهد شد',
  ];

  /// Words that often appear in OTP messages but also in the security or
  /// marketing footer of real transaction SMS ("رمز خود را در اختیار
  /// دیگران قرار ندهید", "جهت ورود به همراه بانک…", "قرعه‌کشی…"). They only
  /// discard a message that carries no transaction evidence of its own.
  static const List<String> softIgnoreKeywords = <String>[
    'رمز',
    'otp',
    'one-time',
    'فعال سازی',
    'فعال‌سازی',
    'غیرفعال',
    'خبرنامه',
    'قرعه',
    'کلمه عبور',
    'کد تایید',
    'کد تأیید',
    'کد ورود',
    'کد فعالسازی',
    'ورود به',
  ];

  /// Kept for callers that list every ignore word (hard + soft).
  static const List<String> ignoreKeywords = <String>[
    ...hardIgnoreKeywords,
    ...softIgnoreKeywords,
  ];

  /// The shape of a one-time password / verification code: the code word
  /// followed (on the same line) by a 4-8 digit code.
  static final RegExp _otpShapeRe = RegExp(
    r'(?:رمز(?:\s*(?:پویا|یکبار|یک\s*بار|دوم|عبور|اینترنتی|ورود))?'
    r'|کد\s*(?:تایید|تأیید|ورود|فعالسازی|فعال\s*سازی|یکبار|یک\s*بار|امنیتی|احراز)'
    r'|کلمه عبور|otp|one-time|verification code|password)'
    r'[^0-9\u06F0-\u06F9\u0660-\u0669\n]{0,24}'
    r'[0-9\u06F0-\u06F9\u0660-\u0669]{4,8}'
    r'(?![0-9\u06F0-\u06F9\u0660-\u0669,\u066C\u060C/:.\-])',
    caseSensitive: false,
  );

  static const List<String> withdrawWords = <String>[
    'برداشت',
    'خرید',
    'خريد',
    'پرداخت',
    'کاهش موجودی',
    'حواله',
    'حوله',
    'اقساط',
    'قسط',
    'از حساب شما پرید',
    'از حساب شما کم شد',
    'بدهکار',
    'کسر گردید',
    'کسر شد',
    'withdraw',
    'purchase',
    'debit',
  ];

  static const List<String> depositWords = <String>[
    'واریز',
    'واريز',
    'وصول',
    'افزایش موجودی',
    'افزايش موجودي',
    'دریافت وجه',
    'دريافت وجه',
    'سود سپرده',
    'انتقال ورودی',
    'انتقال به حساب شما',
    'به حساب شما نشست',
    'به حسابتان نشست',
    'بستانکار',
    'deposit',
    'credited',
  ];

  // ---------------------------------------------------------
  // Patterns
  // ---------------------------------------------------------
  // One number token. Separators (`,` `٬` `،`) only join digit groups when a
  // digit follows, and a space only joins a following group of exactly three
  // digits ("1 500 000"). A space-separated date, time or second number on
  // the same line ("مبلغ 2,000,000 1403/09/28", "برداشت 250,000 12:30") is
  // therefore never glued onto the amount.
  static const String _d = r'0-9\u06F0-\u06F9\u0660-\u0669';
  static const String _num =
      '[$_d](?:[$_d]|[,\u066C\u060C](?=[$_d])|[ \u200c](?=[$_d]{3}(?![$_d])))*';

  static final RegExp _numberRe = RegExp(_num);

  static final RegExp _amountKeywordRe = RegExp(
    '(?:مبلغ|مبلغ کل|amount)[^$_d]{0,10}($_num)',
    caseSensitive: false,
  );

  static final RegExp _verbAmountRe = RegExp(
    r'(?:برداشت|خرید|خريد|پرداخت|حواله|قسط|بدهکار|واریز|واريز|وصول|بستانکار|دریافت\s+وجه|دريافت\s+وجه|withdraw|purchase|debit|deposit|credited)'
    '[^$_d]{0,32}($_num)',
    caseSensitive: false,
  );

  static final RegExp _balanceRe = RegExp(
    '(?:مانده|موجودی|موجودي|balance)[^$_d]{0,10}($_num)',
    caseSensitive: false,
  );

  /// A balance/reference/serial label that directly labels the number that
  /// follows it: only non-digit text on the same line may sit in between.
  /// A label earlier in the message (e.g. a balance line *before* the
  /// amount line) no longer excludes the real amount.
  static final RegExp _labelBeforeRe = RegExp(
    '(?:مانده|موجودی|موجودي|balance|پیگیری|پيگيري|مرجع|سریال|سريال|شناسه|'
    'قرارداد|contract|reference|sequence)[^$_d\\n]{0,24}\$',
    caseSensitive: false,
  );

  // A masked card such as 6104********1234 or 6037-69**-****-1234.
  static final RegExp _cardStarRe = RegExp('[$_d*][$_d*\\-]*[$_d*]');

  static final RegExp _cardWordRe = RegExp(
    r'(?:کارت|كارت|card)[^0-9\u06F0-\u06F9\u0660-\u0669*]{0,8}([0-9\u06F0-\u06F9\u0660-\u0669*]{4,})',
    caseSensitive: false,
  );

  static final RegExp _refRe = RegExp(
    r'(?:پیگیری|پيگيري|مرجع|سریال|سريال|ref|reference|sequence)[^0-9\u06F0-\u06F9\u0660-\u0669]{0,8}([0-9\u06F0-\u06F9\u0660-\u0669]{4,})',
    caseSensitive: false,
  );

  static final RegExp _accountContextRe = RegExp(
    r'(?:حساب|account)(?:\s*(?:شماره|number|no\.?))?\s*[:：\-]?\s*$',
    caseSensitive: false,
  );

  static final RegExp _cardContextRe = RegExp(
    r'(?:کارت|card)\s*[:：\-]?\s*$',
    caseSensitive: false,
  );

  // ---------------------------------------------------------
  // Normalization
  // ---------------------------------------------------------
  static final RegExp _arabicCommaRe = RegExp(
    '(?<=[$_d])\u060C(?=[$_d])',
  );
  static final RegExp _arabicDecimalRe = RegExp(
    '(?<=[$_d])\u066B(?=[$_d])',
  );

  static String normalize(String input) {
    var s = input;
    s = s
        .replaceAll('ي', 'ی')
        .replaceAll('ك', 'ک')
        .replaceAll('ۀ', 'ه')
        .replaceAll('ة', 'ه')
        .replaceAll('\u0640', '') // Arabic Tatweel (کشیده، مثل اصـلاحيه)
        .replaceAll('\u200c', ' ')
        .replaceAll('\u200f', '')
        .replaceAll('\ufeff', '');
    // Arabic comma (U+060C) between digits is a thousands separator, and the
    // Arabic decimal separator (U+066B) is a decimal point — the native
    // receiver reads both the same way.
    if (s.contains('\u060C') || s.contains('\u066B')) {
      s = s
          .replaceAllMapped(_arabicCommaRe, (_) => ',')
          .replaceAllMapped(_arabicDecimalRe, (_) => '.');
    }
    return s;
  }

  static bool _isDigitChar(String c) {
    if (c.isEmpty) return false;
    final code = c.codeUnitAt(0);
    return (code >= 0x30 && code <= 0x39) ||
        (code >= 0x06F0 && code <= 0x06F9) ||
        (code >= 0x0660 && code <= 0x0669);
  }

  /// Convert Arabic and Persian digits to Latin digits.
  static String toLatinDigits(String input) {
    const fa = '۰۱۲۳۴۵۶۷۸۹';
    const ar = '٠١٢٣٤٥٦٧٨٩';
    var s = input;
    for (var i = 0; i < 10; i++) {
      s = s.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
    }
    return s;
  }

  static double _toDouble(String raw) {
    var s = toLatinDigits(raw).replaceAll(RegExp(r'[^0-9.]'), '');
    while (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    return double.tryParse(s) ?? 0;
  }

  /// Keep digits only (for card and identifier comparisons).
  static String digitsOnly(String input) =>
      toLatinDigits(input).replaceAll(RegExp(r'[^0-9]'), '');

  // ---------------------------------------------------------
  // Main API
  // ---------------------------------------------------------
  static ParsedSms parse(
    SmsMessage msg, {
    List<BankRule> extraRules = const <BankRule>[],
    Set<String> disabledRuleIds = const <String>{},
  }) {
    final body = normalize(msg.body);
    final address = normalize(msg.address).toUpperCase();
    // Telecom package notices are never bank transactions, even when a
    // body hint or a stray amount-like number (package volume, USSD code)
    // would otherwise match a bank rule.
    if (isTelecomPackageNotice(msg.address, body)) {
      return ParsedSms(
        message: msg,
        note: 'Non-transaction message (password, code, or notification)'.tr,
      );
    }
    final match = findRuleMatch(
      address,
      body,
      extraRules,
      disabledRuleIds: disabledRuleIds,
    );
    final rule = match?.rule;
    // A bank recognized only from words in the body, sent from a personal
    // mobile number, is the classic fake-deposit SMS: anyone can type
    // "بانک ملت … واریز". It may still be reviewed, but never as a
    // confident bank transaction and never auto-matched to a customer.
    final senderTrusted = match == null || match.bySender
        ? true
        : !looksLikePersonalNumber(msg.address);

    if (isIgnored(body)) {
      return ParsedSms(
        message: msg,
        bankName: rule?.bankName,
        senderTrusted: senderTrusted,
        note: 'Non-transaction message (password, code, or notification)'.tr,
      );
    }

    final direction = detectDirection(body);
    final amount = _extractAmount(body, rule);
    final balance = _extractBalance(body, rule);
    final card = _extractCard(body);
    final ref = _extractReference(body);
    final cardDigits = card == null ? '' : digitsOnly(card);

    // Only a message matched to a built-in or custom bank rule — from a
    // trusted sender — is considered a recognized bank transaction.
    final confident =
        rule != null &&
        senderTrusted &&
        direction != SmsDirection.unknown &&
        amount.value > 0;

    return ParsedSms(
      message: msg,
      bankName: rule?.bankName,
      amount: amount.value,
      currency: amount.currency,
      amountUnit: amount.unit,
      direction: direction,
      cardMask: card,
      cardDigits: cardDigits,
      balance: balance,
      reference: ref,
      confident: confident,
      senderTrusted: senderTrusted,
      note: _buildNote(rule, amount, direction, senderTrusted: senderTrusted),
    );
  }

  /// Whether [address] is a personal Iranian mobile number (09xx…, +989xx…),
  /// i.e. not a bank's alphanumeric sender id or service short code.
  static bool looksLikePersonalNumber(String address) {
    final compact = toLatinDigits(
      address,
    ).replaceAll(RegExp(r'[\s\-()]'), '');
    return _personalNumberRe.hasMatch(compact);
  }

  static final RegExp _personalNumberRe = RegExp(
    r'^(?:\+98|0098|98|0)?9\d{9}$',
  );

  /// Sender ids of the mobile operators. Their package/balance notices
  /// carry volume, duration and USSD numbers that must never be read as a
  /// bank amount.
  static const Set<String> _telecomSenderTokens = <String>{
    'HAMRAH',
    'HAMRAHAVAL',
    'MCI',
    'IRANCELL',
    'MTN',
    'RIGHTEL',
    'همراه',
    'ایرانسل',
    'رایتل',
  };

  /// Whether [address]/[body] is a telecom operator notice — a known
  /// operator sender, or an internet-package notice (volume/expiry/free
  /// tariff) that states no currency amount. A genuine bank SMS about
  /// buying a package states its amount in ریال/تومان and is kept.
  /// Mirrored natively in SmsCandidateDetector.
  static bool isTelecomPackageNotice(String address, String body) {
    final normalizedBody = normalize(body);
    final tokens = normalize(address)
        .toUpperCase()
        .split(_senderTokenSplitRe)
        .where((t) => t.isNotEmpty)
        .toSet();
    final compact = tokens.join();
    if (tokens.any(_telecomSenderTokens.contains) ||
        _telecomSenderTokens.contains(compact)) {
      return true;
    }
    final packageNotice =
        normalizedBody.contains('بسته اینترنت') ||
        normalizedBody.contains('حجم بسته') ||
        normalizedBody.contains('مهلت زمانی بسته');
    if (!packageNotice) return false;
    final packageContext =
        normalizedBody.contains('گیگابایت') ||
        normalizedBody.contains('تعرفه آزاد') ||
        normalizedBody.contains('تمدید خودکار') ||
        normalizedBody.contains('فعالسازی بسته') ||
        normalizedBody.contains('فعال سازی بسته');
    if (!packageContext) return false;
    final lower = normalizedBody.toLowerCase();
    final statesCurrency =
        lower.contains('ریال') ||
        lower.contains('تومان') ||
        lower.contains('rial') ||
        lower.contains('toman');
    return !statesCurrency;
  }

  static List<ParsedSms> parseAll(
    Iterable<SmsMessage> messages, {
    List<BankRule> extraRules = const <BankRule>[],
    Set<String> disabledRuleIds = const <String>{},
  }) => messages
      .map(
        (m) => parse(
          m,
          extraRules: extraRules,
          disabledRuleIds: disabledRuleIds,
        ),
      )
      .toList();

  // ---------------------------------------------------------
  // Bank identification
  // ---------------------------------------------------------
  static BankRule? findRule(
    String upperAddress,
    String body,
    List<BankRule> extraRules, {
    Set<String> disabledRuleIds = const <String>{},
  }) => findRuleMatch(
    upperAddress,
    body,
    extraRules,
    disabledRuleIds: disabledRuleIds,
  )?.rule;

  /// The matching rule and whether it matched the sender (rather than only a
  /// hint in the message body).
  static ({BankRule rule, bool bySender})? findRuleMatch(
    String upperAddress,
    String body,
    List<BankRule> extraRules, {
    Set<String> disabledRuleIds = const <String>{},
  }) {
    // Custom/edited user rules take priority over built-in defaults with the
    // same id, and disabled rules are never used.
    final overriddenIds = {for (final r in extraRules) r.id};
    final rules = [
      ...extraRules,
      ...builtinBankRules.where((b) => !overriddenIds.contains(b.id)),
    ].where((rule) => !disabledRuleIds.contains(rule.id)).toList();

    final tokens = upperAddress
        .split(_senderTokenSplitRe)
        .where((t) => t.isNotEmpty)
        .toSet();
    for (final rule in rules) {
      for (final hint in rule.senderHints) {
        final h = normalize(hint).toUpperCase();
        if (h.isEmpty) continue;
        if (senderMatchesHint(upperAddress, h, tokens: tokens)) {
          return (rule: rule, bySender: true);
        }
      }
    }
    for (final rule in rules) {
      for (final hint in rule.bodyHints) {
        if (hint.isNotEmpty && body.contains(normalize(hint))) {
          return (rule: rule, bySender: false);
        }
      }
    }
    return null;
  }

  static final RegExp _senderTokenSplitRe = RegExp(
    r'[^A-Z0-9\u0600-\u06FF]+',
  );

  /// Digits of a phone-shaped sender without its country/trunk prefix, so
  /// +989…, 09… and 9… forms of the same number compare equal.
  static String _nationalDigits(String value) {
    var digits = digitsOnly(value);
    if (digits.startsWith('0098')) digits = digits.substring(4);
    if (digits.length == 12 && digits.startsWith('98')) {
      digits = digits.substring(2);
    } else if (digits.length == 11 && digits.startsWith('0')) {
      digits = digits.substring(1);
    }
    return digits;
  }
  static final RegExp _allDigitsRe = RegExp(r'^\+?[0-9]+$');

  /// Sender-hint matching. Numeric hints (short codes) may appear inside a
  /// longer address (country prefix). Alphabetic hints match the whole
  /// sender, its start, or one of its words; only long hints (6+ chars) may
  /// match anywhere inside it, so short ids such as BSI, BLU, SINA or SAMAN
  /// no longer match unrelated senders that merely contain those letters.
  static bool senderMatchesHint(
    String upperAddress,
    String upperHint, {
    Set<String>? tokens,
  }) {
    final a = upperAddress;
    final h = upperHint;
    if (h.isEmpty || a.isEmpty) return false;
    if (a == h) return true;
    if (_allDigitsRe.hasMatch(h)) {
      final hintDigits = digitsOnly(h);
      // A full phone-shaped sender (Blu's mobile-shaped number, a landline
      // service number) must match exactly, in any of its +98 / 0 / bare
      // forms — never as a substring of a longer, different number.
      if (hintDigits.length >= 10) {
        return _nationalDigits(a) == _nationalDigits(h);
      }
      return h.length >= 4 && a.contains(h);
    }
    final words =
        tokens ?? a.split(_senderTokenSplitRe).where((t) => t.isNotEmpty).toSet();
    if (h.length >= 3) {
      if (words.contains(h)) return true;
      // "SINABANK", "BLUBANK": the hint followed by a separator or "BANK",
      // never by more letters of another word ("BLUESHOP").
      if (a.startsWith(h)) {
        final rest = a.substring(h.length);
        if (rest.isEmpty ||
            rest.startsWith('BANK') ||
            !RegExp(r'^[A-Z\u0600-\u06FF]').hasMatch(rest)) {
          return true;
        }
      }
      // Compare multi-word hints without separators ("BANK SHAHR" vs
      // "BANK-SHAHR").
      final compactA = a.replaceAll(_senderTokenSplitRe, '');
      final compactH = h.replaceAll(_senderTokenSplitRe, '');
      if (compactH.length >= 6 && compactA.contains(compactH)) return true;
    }
    return false;
  }

  // ---------------------------------------------------------
  // Filter non-financial messages
  // ---------------------------------------------------------
  static bool isIgnored(String body) {
    // Strip "کارمزد" (fee) first because its middle letters ("کا-رمز-د")
    // contain the substring "رمز" (password).
    final cleaned = body.replaceAll('کارمزد', '');
    for (final w in hardIgnoreKeywords) {
      if (cleaned.contains(w)) return true;
    }
    // A real one-time code: a code word followed by a 4-8 digit code.
    if (_otpShapeRe.hasMatch(cleaned)) return true;
    // A soft keyword alone (security/marketing footer) only discards the
    // message when it carries no transaction evidence of its own.
    final lower = cleaned.toLowerCase();
    if (softIgnoreKeywords.any(lower.contains)) {
      return !_hasTransactionEvidence(body);
    }
    return false;
  }

  /// A primary transaction verb (or a signed amount) plus an amount.
  static bool _hasTransactionEvidence(String body) {
    if (detectDirection(body) == SmsDirection.unknown) return false;
    return _extractAmount(body, null).value > 0;
  }

  // ---------------------------------------------------------
  // Transaction direction
  // ---------------------------------------------------------
  static SmsDirection detectDirection(String body) {
    // 1) An explicit + / - sign attached to the transaction amount (common in
    // Melli Bank, Keshavarzi, Refah, Sepah, etc., e.g. "انتقال:4,000,000+" or
    // "قسط:18,080,791-") authoritatively sets deposit (+) vs withdrawal (-).
    final signed = _findSignedAmount(body);
    if (signed != null) {
      return signed.direction;
    }

    // 2) Refunds/reversals and money arriving at the user's own card or
    // account are deposits even though they mention a withdrawal word
    // ("برگشت خرید", "حواله پایا … به حساب شما واریز شد", "انتقال وجه از
    // کارت … به کارت شما").
    if (_reversalRe.hasMatch(body) || _incomingRe.hasMatch(body)) {
      return SmsDirection.deposit;
    }

    // 3) Compare the earliest occurrence of primary deposit vs withdrawal words
    // so trailing fee lines (e.g. "کارمزد: 0 ریال") or counterparty notes
    // never override the main transaction verb at the start of the SMS.
    int? earliestWithdraw;
    for (final w in withdrawWords) {
      final idx = body.indexOf(w);
      if (idx != -1 && (earliestWithdraw == null || idx < earliestWithdraw)) {
        earliestWithdraw = idx;
      }
    }

    int? earliestDeposit;
    for (final w in depositWords) {
      final idx = body.indexOf(w);
      if (idx != -1 && (earliestDeposit == null || idx < earliestDeposit)) {
        earliestDeposit = idx;
      }
    }

    if (earliestDeposit != null && earliestWithdraw != null) {
      return earliestDeposit <= earliestWithdraw
          ? SmsDirection.deposit
          : SmsDirection.withdraw;
    }
    if (earliestWithdraw != null) return SmsDirection.withdraw;
    if (earliestDeposit != null) return SmsDirection.deposit;

    if (body.contains('کسر') || body.contains('کارمزد')) {
      return SmsDirection.withdraw;
    }
    if (body.contains('انتقال')) return SmsDirection.withdraw;
    if (body.contains('شارژ')) return SmsDirection.deposit;
    return SmsDirection.unknown;
  }

  /// Refund / reversal of an earlier debit.
  static final RegExp _reversalRe = RegExp(
    r'برگشت\s*(?:از\s*)?(?:خرید|خريد|وجه|تراکنش|پرداخت|برداشت)|استرداد|عودت\s*(?:وجه)?|reversal|refund',
    caseSensitive: false,
  );

  /// Money arriving at the account holder's own card or account.
  static final RegExp _incomingRe = RegExp(
    r'به\s*(?:کارت|حساب)\s*(?:شما|تان)|به\s*حسابتان|به\s*کارتتان|انتقال\s*ورودی|حواله\s*ورودی',
  );

  static bool _isSignChar(String ch) =>
      ch == '+' || ch == '-' || ch == '−' || ch == '➕' || ch == '➖';

  /// Finds a non-excluded transaction amount (>= 1000) that carries an
  /// explicit `+` or `-` / `−` sign immediately after or before the number
  /// (e.g. `انتقال:4,000,000+`, `قسط:18,080,791-`, `اصلاحیه:20,000,000+`).
  ///
  /// A leading sign only counts when it starts the line or follows a label
  /// (`:` or a word), never when it follows a digit or a card-mask `*`, so the
  /// dashes of "6037-99**-****-1234" are not read as "-1234".
  static _SignedMatch? _findSignedAmount(String body) {
    for (final m in _numberRe.allMatches(body)) {
      final start = m.start;
      final end = m.end;
      if (_isExcludedRange(body, start, end)) continue;
      final value = _toDouble(body.substring(start, end));
      if (value < 1000) continue;

      // Check trailing sign (e.g. "4,000,000+" or "2,600,000-")
      var signIdx = end;
      while (signIdx < body.length && body[signIdx] == ' ') {
        signIdx++;
      }
      if (signIdx < body.length && _isSignChar(body[signIdx])) {
        final ch = body[signIdx];
        final nextIdx = signIdx + 1;
        final next = nextIdx < body.length ? body[nextIdx] : '';
        final followedByDigitOrMask = _isDigitChar(next) || next == '*';
        if (!followedByDigitOrMask) {
          final dir = (ch == '+' || ch == '➕')
              ? SmsDirection.deposit
              : SmsDirection.withdraw;
          return _SignedMatch(value: value, direction: dir, unitEnd: nextIdx);
        }
      }

      // Check leading sign (e.g. "+4,000,000" or "-2,600,000")
      var leadIdx = start - 1;
      while (leadIdx >= 0 && body[leadIdx] == ' ') {
        leadIdx--;
      }
      if (leadIdx >= 0 && _isSignChar(body[leadIdx])) {
        final ch = body[leadIdx];
        var prevIdx = leadIdx - 1;
        while (prevIdx >= 0 && body[prevIdx] == ' ') {
          prevIdx--;
        }
        final prev = prevIdx >= 0 ? body[prevIdx] : '';
        final validLead =
            prev.isEmpty ||
            prev == '\n' ||
            prev == ':' ||
            prev == '：' ||
            (!_isDigitChar(prev) && prev != '*' && !_isSignChar(prev) &&
                prev != '/' && prev != '.' && prev != '_');
        if (validLead) {
          final dir = (ch == '+' || ch == '➕')
              ? SmsDirection.deposit
              : SmsDirection.withdraw;
          return _SignedMatch(value: value, direction: dir, unitEnd: end);
        }
      }
    }
    return null;
  }

  // ---------------------------------------------------------
  // Amount
  // ---------------------------------------------------------
  static _Amount _extractAmount(String body, BankRule? rule) {
    // 1) Look for a value following “amount”. The same exclusions apply as
    // for every other path (a date/card/balance number is never the amount).
    for (final kw in _amountKeywordRe.allMatches(body)) {
      final captured = kw.group(1)!;
      final valueEnd = kw.end;
      final valueStart = valueEnd - captured.length;
      if (_isExcludedRange(body, valueStart, valueEnd)) continue;
      final v = _toDouble(captured);
      if (v > 0) return _convert(v, _unitAfter(body, valueEnd), rule);
    }

    // 2) Look for a number immediately followed by a currency unit.
    for (final m in _numberRe.allMatches(body)) {
      if (_isExcluded(body, m)) continue;
      final unit = _unitAfter(body, m.end);
      if (unit.isNotEmpty) {
        final v = _toDouble(m.group(0)!);
        if (v > 0) return _convert(v, unit, rule);
      }
    }

    // 3) Look for a signed transaction amount (e.g. "انتقال:4,000,000+" or
    // "قسط:18,080,791-").
    final signed = _findSignedAmount(body);
    if (signed != null && signed.value > 0) {
      return _convert(signed.value, _unitAfter(body, signed.unitEnd), rule);
    }

    // 4) A number following the transaction verb (e.g. “برداشت 10,000,000”).
    // Many banks omit the word “مبلغ” and the currency unit in these messages.
    for (final m in _verbAmountRe.allMatches(body)) {
      final captured = m.group(1)!;
      final valueEnd = m.end;
      final valueStart = valueEnd - captured.length;
      if (_isExcludedRange(body, valueStart, valueEnd)) continue;
      final value = _toDouble(captured);
      if (value > 0) {
        return _convert(value, _unitAfter(body, valueEnd), rule);
      }
    }

    // 5) A conservative fallback is allowed only when exactly one significant
    // number remains and the message has a recognized transaction direction.
    final candidates = <double>[];
    for (final m in _numberRe.allMatches(body)) {
      if (_isExcluded(body, m)) continue;
      final value = _toDouble(m.group(0)!);
      if (value >= 1000) candidates.add(value);
    }
    if (candidates.length == 1 &&
        detectDirection(body) != SmsDirection.unknown) {
      return _convert(candidates.single, '', rule);
    }
    return const _Amount(0, 'IRT', '');
  }

  static _Amount _convert(double value, String unit, BankRule? rule) {
    switch (unit) {
      case 'rial':
        return _Amount(value / 10, 'IRT', 'rial');
      case 'usd':
        return _Amount(value, 'USD', 'usd');
      case 'eur':
        return _Amount(value, 'EUR', 'eur');
      case 'toman':
        return _Amount(value, 'IRT', 'toman');
      default:
        // No unit specified; use the bank’s default unit (flagged with `?`).
        if (rule != null && rule.defaultUnit == AmountUnit.toman) {
          return _Amount(value, 'IRT', 'toman?');
        }
        if (rule != null) return _Amount(value / 10, 'IRT', 'rial?');
        // No unit and no bank rule (a pasted message from an unknown bank):
        // Iranian bank SMS are overwhelmingly in Rials, so assume Rials like
        // custom rules do, and flag it ('unknown?') so the review sheet asks
        // the user to confirm the unit instead of guessing silently.
        return _Amount(value / 10, 'IRT', 'unknown?');
    }
  }

  /// Detect the currency unit within 16 characters after the number.
  static String _unitAfter(String body, int endIndex) {
    if (endIndex >= body.length) return '';
    final tail = body
        .substring(endIndex, (endIndex + 16).clamp(0, body.length))
        .toLowerCase();
    if (tail.contains('ریال') ||
        tail.contains('ريال') ||
        tail.contains('rial')) {
      return 'rial';
    }
    if (tail.contains('تومان') || tail.contains('toman')) return 'toman';
    if (tail.contains('دلار') ||
        tail.contains('dollar') ||
        tail.contains('usd')) {
      return 'usd';
    }
    if (tail.contains('یورو') || tail.contains('euro')) return 'eur';
    return '';
  }

  /// Should this number be excluded from amount detection?
  /// (For example, a date, card digits, balance, or reference number.)
  static bool _isExcluded(String body, Match m) =>
      _isExcludedRange(body, m.start, m.end);

  static bool _isExcludedRange(String body, int start, int end) {
    // Adjacent to an asterisk (part of a card number).
    if (start > 0 && body[start - 1] == '*') return true;
    if (end < body.length && body[end] == '*') return true;
    // Part of a dashed/spaced card mask ("6037-99**-****-1234").
    if (_nearCardMask(body, start, end)) return true;

    // Part of a date, time, or dotted deposit number (e.g. 1405/07/12,
    // 0724-10:35, 11/18_00:43, 10.10001439.1, 777.800.12345678.1).
    final after = end < body.length ? body[end] : '';
    final before = start > 0 ? body[start - 1] : '';
    if ((after == '/' || after == '-' || after == '.' || after == ':') &&
        end + 1 < body.length) {
      if (_isDigitChar(body[end + 1])) return true;
    }
    if (before == '/' || before == '_' || after == '_') return true;
    if ((before == '-' || before == '.' || before == ':') &&
        start >= 2 &&
        _isDigitChar(body[start - 2])) {
      return true;
    }

    // Account and card numbers are identifiers, not transaction amounts.
    final headStart = (start - 40).clamp(0, body.length);
    final head = body.substring(headStart, start);
    if (_accountContextRe.hasMatch(head) || _cardContextRe.hasMatch(head)) {
      return true;
    }

    // Balance and reference/serial numbers are not the transaction amount —
    // but only when the label belongs to *this* number (same line, nothing
    // numeric in between).
    if (_labelBeforeRe.hasMatch(head)) return true;
    return false;
  }

  /// Whether the number at [start, end) is a group of a card mask: walking
  /// over the digits and dashes it is chained to reaches a `*`.
  static bool _nearCardMask(String body, int start, int end) {
    bool chainChar(String c) => _isDigitChar(c) || c == '-' || c == '*';
    var i = start - 1;
    var steps = 0;
    while (i >= 0 && steps < 24) {
      final c = body[i];
      if (c == '*') return true;
      if (c == ' ' && i > 0 && body[i - 1] == '*') return true;
      if (!chainChar(c)) break;
      i--;
      steps++;
    }
    i = end;
    steps = 0;
    while (i < body.length && steps < 24) {
      final c = body[i];
      if (c == '*') return true;
      if (c == ' ' && i + 1 < body.length && body[i + 1] == '*') return true;
      if (!chainChar(c)) break;
      i++;
      steps++;
    }
    return false;
  }

  // ---------------------------------------------------------
  // Account balance
  // ---------------------------------------------------------
  static double? _extractBalance(String body, BankRule? rule) {
    final m = _balanceRe.firstMatch(body);
    if (m == null) return null;
    final v = _toDouble(m.group(1)!.trim());
    if (v <= 0) return null;
    final converted = _convert(v, _unitAfter(body, m.end), rule);
    return converted.value;
  }

  // ---------------------------------------------------------
  // Card number
  // ---------------------------------------------------------
  static String? _extractCard(String body) {
    for (final star in _cardStarRe.allMatches(body)) {
      final raw = star.group(0)!;
      if ('*'.allMatches(raw).length < 2) continue;
      if (!raw.contains('**')) continue;
      if (digitsOnly(raw).length >= 4) return raw;
    }
    final word = _cardWordRe.firstMatch(body);
    if (word != null) {
      final raw = word.group(1)!.trim();
      if (digitsOnly(raw).length >= 4) return raw;
    }
    return null;
  }

  // ---------------------------------------------------------
  // Reference number
  // ---------------------------------------------------------
  static String? _extractReference(String body) {
    final m = _refRe.firstMatch(body);
    if (m == null) return null;
    final v = m.group(1)!.trim();
    return v.isEmpty ? null : v;
  }

  /// Per-message facts that tell two same-amount SMS apart: the bank's
  /// reference/tracking number and the reported balance, as digits. A real
  /// second deposit changes the balance and gets a new reference; a repeated
  /// confirmation of the same event does not.
  static ({String? reference, String? balance}) discriminatorsOf(
    String rawBody,
  ) {
    final body = normalize(rawBody);
    final ref = _extractReference(body);
    final b = _balanceRe.firstMatch(body);
    final refDigits = ref == null ? '' : digitsOnly(ref);
    final balanceDigits = b == null ? '' : digitsOnly(b.group(1)!);
    return (
      reference: refDigits.isEmpty ? null : refDigits,
      balance: balanceDigits.isEmpty ? null : balanceDigits,
    );
  }

  // ---------------------------------------------------------
  // Match to a customer (card or number mapping)
  // ---------------------------------------------------------
  /// Does this SMS match one of the customer’s bank identifiers?
  ///
  /// Only real card/account numbers are compared: the masked card, or a
  /// digit run that is labelled as a card/account/IBAN number. Digits inside
  /// the amount, balance, date or reference are never searched, so a last-4
  /// identifier "1234" no longer matches an amount of "1,234,000", and a
  /// BIN-only identifier ("6037") never matches every card of that bank.
  static bool matchesIdentifiers(ParsedSms sms, List<String> identifiers) {
    final ids = [
      for (final raw in identifiers)
        if (digitsOnly(raw).length >= 4) digitsOnly(raw),
    ];
    if (ids.isEmpty) return false;
    final mask = sms.cardMask;
    if (mask != null && mask.contains('*')) {
      final groups = toLatinDigits(mask).split(RegExp(r'\*+'));
      final prefix = digitsOnly(groups.first);
      final suffix = digitsOnly(groups.last);
      for (final id in ids) {
        if (_matchesMaskedCard(id, prefix, suffix)) return true;
      }
    }
    final body = toLatinDigits(normalize(sms.message.body));
    for (final run in _labelledNumberRe.allMatches(body)) {
      final digits = digitsOnly(run.group(1)!);
      if (digits.length < 4) continue;
      for (final id in ids) {
        if (digits == id) return true;
        // The last digits of a full card/account number.
        if (digits.length >= 8 && id.length >= 4 && digits.endsWith(id)) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _matchesMaskedCard(String id, String prefix, String suffix) {
    if (suffix.length < 4) return false;
    // Identifier is the visible last digits ("1234").
    if (id.length <= suffix.length) return suffix.endsWith(id);
    // A full card number: its start and end must both agree with the mask.
    return id.length >= 12 &&
        id.endsWith(suffix) &&
        (prefix.isEmpty || id.startsWith(prefix));
  }

  /// A card/account/IBAN number with its label on the same line, such as
  /// "کارت 6104337712341234", "حساب: 0123456789" or "شبا IR12…".
  static final RegExp _labelledNumberRe = RegExp(
    r'(?:کارت|حساب|شبا|card|account)[^0-9\n*]{0,12}([0-9]{4,}(?:[\- ][0-9]{4})*)(?![0-9\-]*\*)',
    caseSensitive: false,
  );

  static String _buildNote(
    BankRule? rule,
    _Amount amount,
    SmsDirection dir, {
    bool senderTrusted = true,
  }) {
    // The note is rendered verbatim on the review cards, so it is built
    // in the active language; `bankName` itself stays an untranslated key
    // for callers that render it separately.
    final parts = <String>[];
    if (rule != null) parts.add(rule.bankName.tr);
    if (!senderTrusted) {
      parts.add('Not from a bank sender — verify in your bank app'.tr);
    }
    if (amount.unit == 'rial') {
      parts.add('Amount converted from Rials to Tomans'.tr);
    }
    if (amount.unit == 'rial?') {
      parts.add('Amount assumed to be in Rials (bank rule)'.tr);
    }
    if (amount.unit == 'toman?') {
      parts.add('Amount assumed to be in Tomans (bank rule)'.tr);
    }
    if (amount.unit == 'unknown?') {
      parts.add('No currency unit in the SMS; assumed Rials — check it'.tr);
    }
    if (dir == SmsDirection.unknown) {
      parts.add('Transaction direction could not be determined'.tr);
    }
    return parts.join(' · ');
  }
}

/// Extracted amount result (value, currency, and detected unit).
class _Amount {
  final double value;
  final String currency;
  final String unit;
  const _Amount(this.value, this.currency, this.unit);
}

class _SignedMatch {
  final double value;
  final SmsDirection direction;
  final int unitEnd;
  const _SignedMatch({
    required this.value,
    required this.direction,
    required this.unitEnd,
  });
}
