import 'package:material_ui/material_ui.dart';
import 'package:shamsi_date/shamsi_date.dart';

import '../core/format_utils.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';

/// Sentinel for nullable copyWith fields: distinguishes "leave as is"
/// (argument omitted) from "clear it" (argument explicitly null).
const Object _unset = Object();

/// Best-effort total volume, in GB, mentioned in a plan/subscription name
/// such as `1 month, 50 GB` or `۱ ماه، ۵۰ گیگ`. Used only to prefill the
/// volume field in the subscription form — never saved silently, because
/// a name is a label, not a measurement. Returns null when the name does
/// not state a volume (unlimited plans included).
double? planVolumeGbFromName(String name) {
  var text = name;
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  const ar = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    text = text.replaceAll(fa[i], '$i').replaceAll(ar[i], '$i');
  }
  text = text.replaceAll('٫', '.');
  final match = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*(?:gb|gigabytes?|گیگابایت|گیگ)',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return null;
  final value = double.tryParse(match.group(1)!.replaceAll(',', '.'));
  return value != null && value.isFinite && value > 0 ? value : null;
}

/// ============================================================
///  Data models for the VPN ledger.
///  All models are stored as Maps (compatible with Hive and JSON).
/// ============================================================

/// ----- Currency -----
class CurrencyDef {
  final String code; // IRT, USD, USDT, EUR ...
  final String name; // Toman, US dollars, etc.
  final String symbol; // Toman, $, etc.
  final double rateToBase; // Base-currency value of one unit of this currency.
  final int decimals;

  const CurrencyDef({
    required this.code,
    required this.name,
    required this.symbol,
    required this.rateToBase,
    this.decimals = 0,
  });

  bool get isBase => rateToBase == 1;

  CurrencyDef copyWith({
    String? name,
    String? symbol,
    double? rateToBase,
    int? decimals,
  }) => CurrencyDef(
    code: code,
    name: name ?? this.name,
    symbol: symbol ?? this.symbol,
    rateToBase: rateToBase ?? this.rateToBase,
    decimals: decimals ?? this.decimals,
  );

  Map<String, dynamic> toMap() => {
    'code': code,
    'name': name,
    'symbol': symbol,
    'rateToBase': rateToBase,
    'decimals': decimals,
  };

  factory CurrencyDef.fromMap(Map map) => CurrencyDef(
    code: '${map['code']}',
    name: '${map['name'] ?? map['code']}',
    symbol: '${map['symbol'] ?? map['code']}',
    rateToBase: (map['rateToBase'] as num?)?.toDouble() ?? 1,
    decimals: (map['decimals'] as num?)?.toInt() ?? 0,
  );
}

/// ----- App settings -----
class AppSettings {
  final String businessName;
  final String baseCurrency; // Base currency code (default: IRT = Toman).
  final List<CurrencyDef> currencies;
  final bool persianDigits;
  final String languageCode; // fa (default) | en
  final int reminderDays; // Days before expiry to send a reminder.
  final String? pinHash; // Optional app lock.
  final bool biometricUnlock; // Fingerprint/face on top of the PIN.
  final String themeMode; // system | light | dark
  final double openingCash; // Initial cash/bank balance.
  final bool setupDone; // Whether initial setup is complete.

  /// Whether the one-time permissions intro (SMS + notifications) has been
  /// shown; the user may grant or skip optional permissions.
  final bool permissionsIntroDone;

  /// Whether the one-time gesture tour has been shown; until then the
  /// shell opens it once on first frame so the gestures are discoverable.
  final bool gestureTourSeen;

  // ---- Bank SMS ----
  /// Built-in or custom rules turned off; empty preserves legacy behavior.
  ///
  /// Android inbox messages must match an enabled rule before they enter the
  /// review queue. Pasted messages can still be added manually.
  final List<String> disabledSmsRuleIds;

  // ---- Daily expense reminder ----
  final bool dailyReminder; // Whether the daily reminder is enabled.
  final int reminderHour; // Reminder hour (0–23).
  final int reminderMinute; // Reminder minute.
  /// Android device-specific notification sound URI; omitted from backups.
  final String? notificationSoundUri;
  final String? notificationSoundName;

  /// Encoded dashboard section order/visibility per scope
  /// (see DashboardLayout.encode); empty means the quiet default.
  final String dashboardLayoutPersonal;
  final String dashboardLayoutBusiness;

  const AppSettings({
    this.businessName = 'My VPN Business',
    this.baseCurrency = 'IRT',
    this.currencies = defaultCurrencies,
    this.persianDigits = true,
    this.languageCode = 'fa',
    this.reminderDays = 3,
    this.pinHash,
    this.biometricUnlock = false,
    this.themeMode = 'system',
    this.openingCash = 0,
    this.setupDone = false,
    this.permissionsIntroDone = false,
    this.gestureTourSeen = false,
    this.disabledSmsRuleIds = const [],
    this.dailyReminder = false,
    this.reminderHour = 21,
    this.reminderMinute = 0,
    this.notificationSoundUri,
    this.notificationSoundName,
    this.dashboardLayoutPersonal = '',
    this.dashboardLayoutBusiness = '',
  });

  /// Default currencies: Toman (base) plus currencies commonly used by VPN sellers.
  static const defaultCurrencies = <CurrencyDef>[
    CurrencyDef(
      code: 'IRT',
      name: 'Toman',
      symbol: 'Toman',
      rateToBase: 1,
      decimals: 0,
    ),
    CurrencyDef(
      code: 'USD',
      name: 'US Dollar',
      symbol: r'$',
      rateToBase: 130000,
      decimals: 2,
    ),
    CurrencyDef(
      code: 'USDT',
      name: 'Tether',
      symbol: 'USDT',
      rateToBase: 130000,
      decimals: 2,
    ),
    CurrencyDef(
      code: 'EUR',
      name: 'Euro',
      symbol: '€',
      rateToBase: 140000,
      decimals: 2,
    ),
  ];

  /// Display lookup. An unknown [code] keeps its own code as name and
  /// symbol (labelling €100 as "100 Toman" hid the problem), but its rate
  /// is a placeholder: **never snapshot a write from this** — use
  /// [currencyOrNull] and refuse unknown codes.
  CurrencyDef currency(String code) {
    final found = currencyOrNull(code);
    if (found != null) return found;
    final fallback = currencies.isNotEmpty
        ? currencies.first
        : const CurrencyDef(
            code: 'IRT',
            name: 'Toman',
            symbol: 'Toman',
            rateToBase: 1,
          );
    if (code.trim().isEmpty) return fallback;
    return CurrencyDef(
      code: code,
      name: code,
      symbol: code,
      rateToBase: fallback.rateToBase,
      decimals: 2,
    );
  }

  /// The definition of [code], or null when the currency is not in the
  /// table. Writes must use this (or [hasCurrency]) instead of
  /// [currency]: the display fallback below would otherwise snapshot an
  /// unknown currency at the first currency's rate (normally Toman at
  /// 1), so €100 would silently be booked as 100 Toman.
  CurrencyDef? currencyOrNull(String code) {
    for (final c in currencies) {
      if (c.code == code) return c;
    }
    return null;
  }

  bool hasCurrency(String code) => currencyOrNull(code) != null;

  /// Current rate of every defined currency, code → rate to base. Used to
  /// revalue foreign-currency contact balances at today's rate.
  Map<String, double> get currentRates => {
    for (final c in currencies) c.code: c.rateToBase,
  };

  CurrencyDef get base => currency(baseCurrency);

  String symbolOf(String code) => currency(code).symbol;

  AppSettings copyWith({
    String? businessName,
    String? baseCurrency,
    List<CurrencyDef>? currencies,
    bool? persianDigits,
    String? languageCode,
    int? reminderDays,
    String? pinHash,
    bool clearPin = false,
    bool? biometricUnlock,
    String? themeMode,
    double? openingCash,
    bool? setupDone,
    bool? permissionsIntroDone,
    bool? gestureTourSeen,
    List<String>? disabledSmsRuleIds,
    bool? dailyReminder,
    int? reminderHour,
    int? reminderMinute,
    String? notificationSoundUri,
    String? notificationSoundName,
    bool clearNotificationSound = false,
    String? dashboardLayoutPersonal,
    String? dashboardLayoutBusiness,
  }) => AppSettings(
    businessName: businessName ?? this.businessName,
    baseCurrency: baseCurrency ?? this.baseCurrency,
    currencies: currencies ?? this.currencies,
    persianDigits: persianDigits ?? this.persianDigits,
    languageCode: languageCode ?? this.languageCode,
    reminderDays: reminderDays ?? this.reminderDays,
    pinHash: clearPin ? null : (pinHash ?? this.pinHash),
    // No PIN means no lock at all, so biometrics cannot outlive it.
    biometricUnlock: clearPin
        ? false
        : (biometricUnlock ?? this.biometricUnlock),
    themeMode: themeMode ?? this.themeMode,
    openingCash: openingCash ?? this.openingCash,
    setupDone: setupDone ?? this.setupDone,
    permissionsIntroDone:
        permissionsIntroDone ?? this.permissionsIntroDone,
    gestureTourSeen: gestureTourSeen ?? this.gestureTourSeen,
    disabledSmsRuleIds: disabledSmsRuleIds ?? this.disabledSmsRuleIds,
    dailyReminder: dailyReminder ?? this.dailyReminder,
    reminderHour: reminderHour ?? this.reminderHour,
    reminderMinute: reminderMinute ?? this.reminderMinute,
    notificationSoundUri: clearNotificationSound
        ? null
        : (notificationSoundUri ?? this.notificationSoundUri),
    notificationSoundName: clearNotificationSound
        ? null
        : (notificationSoundName ?? this.notificationSoundName),
    dashboardLayoutPersonal:
        dashboardLayoutPersonal ?? this.dashboardLayoutPersonal,
    dashboardLayoutBusiness:
        dashboardLayoutBusiness ?? this.dashboardLayoutBusiness,
  );

  /// [includeAppLock] and [includeDeviceNotificationSound] are turned off
  /// when writing a backup file. Both describe this phone rather than the
  /// ledger, and a backup is routinely shared through a messaging app.
  Map<String, dynamic> toMap({
    bool includeDeviceNotificationSound = true,
    bool includeAppLock = true,
  }) => {
    'businessName': businessName,
    'baseCurrency': baseCurrency,
    'currencies': currencies.map((e) => e.toMap()).toList(),
    'persianDigits': persianDigits,
    'languageCode': languageCode,
    'reminderDays': reminderDays,
    if (includeAppLock) ...{
      'pinHash': pinHash,
      'biometricUnlock': biometricUnlock,
    },
    'themeMode': themeMode,
    'openingCash': openingCash,
    'setupDone': setupDone,
    'permissionsIntroDone': permissionsIntroDone,
    'gestureTourSeen': gestureTourSeen,
    'disabledSmsRuleIds': disabledSmsRuleIds,
    'dashboardLayoutPersonal': dashboardLayoutPersonal,
    'dashboardLayoutBusiness': dashboardLayoutBusiness,
    'dailyReminder': dailyReminder,
    'reminderHour': reminderHour,
    'reminderMinute': reminderMinute,
    if (includeDeviceNotificationSound) ...{
      'notificationSoundUri': notificationSoundUri,
      'notificationSoundName': notificationSoundName,
    },
  };

  factory AppSettings.fromMap(Map map) => AppSettings(
    businessName: '${map['businessName'] ?? 'My VPN Business'}',
    baseCurrency: '${map['baseCurrency'] ?? 'IRT'}',
    currencies:
        (map['currencies'] as List?)
            ?.map((e) => CurrencyDef.fromMap(Map.from(e as Map)))
            .toList() ??
        defaultCurrencies,
    persianDigits: map['persianDigits'] as bool? ?? true,
    languageCode: map['languageCode'] == 'en' ? 'en' : 'fa',
    reminderDays: (map['reminderDays'] as num?)?.toInt() ?? 3,
    pinHash: map['pinHash'] as String?,
    biometricUnlock: map['biometricUnlock'] as bool? ?? false,
    themeMode: '${map['themeMode'] ?? 'system'}',
    openingCash: (map['openingCash'] as num?)?.toDouble() ?? 0,
    setupDone: map['setupDone'] as bool? ?? false,
    permissionsIntroDone:
        map['permissionsIntroDone'] as bool? ?? false,
    gestureTourSeen: map['gestureTourSeen'] as bool? ?? false,
    disabledSmsRuleIds: (map['disabledSmsRuleIds'] as List? ?? const [])
        .map((e) => '$e')
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(),
    dashboardLayoutPersonal: '${map['dashboardLayoutPersonal'] ?? ''}',
    dashboardLayoutBusiness: '${map['dashboardLayoutBusiness'] ?? ''}',
    dailyReminder: map['dailyReminder'] as bool? ?? false,
    reminderHour: (map['reminderHour'] as num?)?.toInt() ?? 21,
    reminderMinute: (map['reminderMinute'] as num?)?.toInt() ?? 0,
    notificationSoundUri: map['notificationSoundUri'] as String?,
    notificationSoundName: map['notificationSoundName'] as String?,
  );
}

/// ----- Transaction scope: business or personal -----
enum TxnScope {
  business, // Belongs to the business (VPN sales).
  personal; // Belongs to personal finances.

  String get label => switch (this) {
    TxnScope.business => 'Business',
    TxnScope.personal => 'Personal',
  }.tr;

  /// Display hint used in forms.
  String get hint => switch (this) {
    TxnScope.business => 'Included in business profit and loss',
    TxnScope.personal => 'Excluded from business profit and loss',
  }.tr;
}

/// ----- Income and expense category -----
class Category {
  final String id;
  final String name;
  final TxnKind kind; // Only income and expense are valid here.
  final int sortOrder;
  final TxnScope
  scope; // Whether this category is for business or personal use.
  /// One level of nesting: a category can sit inside another one of the
  /// same kind and scope ("car" -> "fuel"). Null means top-level.
  final String? parentId;

  /// Whether this category or subcategory is pinned as a 1-tap shortcut
  /// on the transaction recording sheet.
  final bool isShortcut;

  const Category({
    required this.id,
    required this.name,
    required this.kind,
    this.sortOrder = 0,
    this.scope = TxnScope.business,
    this.parentId,
    this.isShortcut = false,
  });

  Category copyWith({
    String? name,
    TxnKind? kind,
    int? sortOrder,
    TxnScope? scope,
    String? parentId,
    bool clearParentId = false,
    bool? isShortcut,
  }) => Category(
    id: id,
    name: name ?? this.name,
    kind: kind ?? this.kind,
    sortOrder: sortOrder ?? this.sortOrder,
    scope: scope ?? this.scope,
    parentId: clearParentId ? null : (parentId ?? this.parentId),
    isShortcut: isShortcut ?? this.isShortcut,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'sortOrder': sortOrder,
    'scope': scope.name,
    'parentId': parentId,
    'isShortcut': isShortcut,
  };

  factory Category.fromMap(Map map) => Category(
    id: '${map['id']}',
    name: '${map['name']}',
    kind: TxnKind.values.firstWhere(
      (k) => k.name == map['kind'],
      orElse: () => TxnKind.expense,
    ),
    parentId: map['parentId'] as String?,
    sortOrder: (map['sortOrder'] as num?)?.toInt() ?? 0,
    scope: TxnScope.values.firstWhere(
      (v) => v.name == map['scope'],
      orElse: () => TxnScope.business,
    ),
    isShortcut: map['isShortcut'] as bool? ?? false,
  );
}

/// ----- Contact (customer or supplier) -----
class Customer {
  final String id;
  final String name;
  final String phone;
  final String telegram;
  final String note;
  final double openingBalance; // Positive means they already owed us; negative means we owed them.
  final DateTime createdAt;
  final bool archived;

  /// Customer bank identifiers used for automatic SMS matching.
  /// (For example, the last four digits or the full card number.)
  final List<String> bankIdentifiers;

  /// Day the customer promised to pay, if one was recorded. Null means
  /// no promise — never guessed from the debt age or expiry.
  final DateTime? paymentPromiseDate;

  const Customer({
    required this.id,
    required this.name,
    this.phone = '',
    this.telegram = '',
    this.note = '',
    this.openingBalance = 0,
    required this.createdAt,
    this.archived = false,
    this.bankIdentifiers = const [],
    this.paymentPromiseDate,
  });

  Customer copyWith({
    String? name,
    String? phone,
    String? telegram,
    String? note,
    double? openingBalance,
    bool? archived,
    List<String>? bankIdentifiers,
    Object? paymentPromiseDate = _unset,
  }) => Customer(
    id: id,
    name: name ?? this.name,
    phone: phone ?? this.phone,
    telegram: telegram ?? this.telegram,
    note: note ?? this.note,
    openingBalance: openingBalance ?? this.openingBalance,
    createdAt: createdAt,
    archived: archived ?? this.archived,
    bankIdentifiers: bankIdentifiers ?? this.bankIdentifiers,
    paymentPromiseDate: identical(paymentPromiseDate, _unset)
        ? this.paymentPromiseDate
        : paymentPromiseDate as DateTime?,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'phone': phone,
    'telegram': telegram,
    'note': note,
    'openingBalance': openingBalance,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'archived': archived,
    'bankIdentifiers': bankIdentifiers,
    'paymentPromiseDate': paymentPromiseDate?.millisecondsSinceEpoch,
  };

  factory Customer.fromMap(Map map) => Customer(
    id: '${map['id']}',
    // `?? ''` like the free-text fields below: without it a record that has
    // no `name` key at all decodes to the literal string "null" and is then
    // printed as the contact's name.
    name: '${map['name'] ?? ''}',
    phone: '${map['phone'] ?? ''}',
    telegram: '${map['telegram'] ?? ''}',
    note: '${map['note'] ?? ''}',
    openingBalance: (map['openingBalance'] as num?)?.toDouble() ?? 0,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      (map['createdAt'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    ),
    archived: map['archived'] as bool? ?? false,
    bankIdentifiers: (map['bankIdentifiers'] as List? ?? const [])
        .map((e) => '$e')
        .where((e) => e.trim().isNotEmpty)
        .toList(),
    // Absent in every record written before 1.7.26: null, not a guess.
    paymentPromiseDate: map['paymentPromiseDate'] is num
        ? DateTime.fromMillisecondsSinceEpoch(
            (map['paymentPromiseDate'] as num).toInt(),
          )
        : null,
  );

  /// The single grapheme shown in this contact's avatar.
  ///
  /// Never `name.characters.first` directly: that throws `StateError: No
  /// element` on an empty string, and an empty name is reachable — the entry
  /// form refuses one, but a record decoded from storage does not have to have
  /// gone through the form. One blank name used to be enough to take the whole
  /// customers list down with a red screen, on every launch, with no way to
  /// reach the record that caused it. A placeholder glyph keeps the list
  /// renderable so the row can still be opened, edited, or deleted.
  ///
  /// Grapheme-aware (`characters`, not `substring`) so a name that starts with
  /// an emoji or a combined mark keeps its first visible character whole.
  String get initial {
    final trimmed = name.trim();
    return trimmed.isEmpty ? '؟' : trimmed.characters.first;
  }
}

/// ----- Subscription -----
class Subscription {
  final String id;
  final String customerId;
  final String? planId; // Selected plan (optional).
  final String planName; // For example: 1 month, 50 GB, 2 devices.
  final DateTime startDate;
  final DateTime endDate;
  final double amount; // Sale amount.
  final String currency; // Currency code.
  final int deviceCount;
  final String note;
  final bool autoRenew;
  final DateTime createdAt;

  /// Optional data volume, in GB. poolland has no panel sync, so these
  /// are entered by hand (or inherited from the plan/previous period);
  /// null means "not recorded", never zero. The dashboard's
  /// near-volume-limit count only uses subscriptions where both are
  /// known — it never guesses volume from the expiry date.
  final double? dataLimitGb;
  final double? usedGb;

  /// When [usedGb] was last entered/changed, if known.
  final DateTime? volumeUpdatedAt;

  const Subscription({
    required this.id,
    required this.customerId,
    this.planId,
    required this.planName,
    required this.startDate,
    required this.endDate,
    this.amount = 0,
    this.currency = 'IRT',
    this.deviceCount = 1,
    this.note = '',
    this.autoRenew = false,
    required this.createdAt,
    this.dataLimitGb,
    this.usedGb,
    this.volumeUpdatedAt,
  });

  /// Used share of the volume limit, or null when either side is unknown
  /// (or the limit is not a positive finite number). Can exceed 1.
  double? get volumeRatio {
    final limit = dataLimitGb;
    final used = usedGb;
    if (limit == null || used == null) return null;
    if (!limit.isFinite || !used.isFinite || limit <= 0 || used < 0) {
      return null;
    }
    return used / limit;
  }

  /// Inclusive calendar days. Calendar arithmetic (not `Duration`) so a
  /// DST change inside the period cannot drop a day.
  int get durationDays => J.daysBetween(startDate, endDate) + 1;

  Subscription copyWith({
    String? customerId,
    String? planId,
    String? planName,
    DateTime? startDate,
    DateTime? endDate,
    double? amount,
    String? currency,
    int? deviceCount,
    String? note,
    bool? autoRenew,
    Object? dataLimitGb = _unset,
    Object? usedGb = _unset,
    Object? volumeUpdatedAt = _unset,
  }) => Subscription(
    id: id,
    customerId: customerId ?? this.customerId,
    planId: planId ?? this.planId,
    planName: planName ?? this.planName,
    startDate: startDate ?? this.startDate,
    endDate: endDate ?? this.endDate,
    amount: amount ?? this.amount,
    currency: currency ?? this.currency,
    deviceCount: deviceCount ?? this.deviceCount,
    note: note ?? this.note,
    autoRenew: autoRenew ?? this.autoRenew,
    createdAt: createdAt,
    dataLimitGb: identical(dataLimitGb, _unset)
        ? this.dataLimitGb
        : (dataLimitGb as num?)?.toDouble(),
    usedGb: identical(usedGb, _unset) ? this.usedGb : (usedGb as num?)?.toDouble(),
    volumeUpdatedAt: identical(volumeUpdatedAt, _unset)
        ? this.volumeUpdatedAt
        : volumeUpdatedAt as DateTime?,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'customerId': customerId,
    'planId': planId,
    'planName': planName,
    'startDate': startDate.millisecondsSinceEpoch,
    'endDate': endDate.millisecondsSinceEpoch,
    'amount': amount,
    'currency': currency,
    'deviceCount': deviceCount,
    'note': note,
    'autoRenew': autoRenew,
    'createdAt': createdAt.millisecondsSinceEpoch,
    'dataLimitGb': dataLimitGb,
    'usedGb': usedGb,
    'volumeUpdatedAt': volumeUpdatedAt?.millisecondsSinceEpoch,
  };

  factory Subscription.fromMap(Map map) => Subscription(
    id: '${map['id']}',
    customerId: '${map['customerId']}',
    planId: map['planId'] as String?,
    planName: '${map['planName'] ?? ''}',
    startDate: DateTime.fromMillisecondsSinceEpoch(
      (map['startDate'] as num).toInt(),
    ),
    endDate: DateTime.fromMillisecondsSinceEpoch(
      (map['endDate'] as num).toInt(),
    ),
    amount: (map['amount'] as num?)?.toDouble() ?? 0,
    currency: '${map['currency'] ?? 'IRT'}',
    deviceCount: (map['deviceCount'] as num?)?.toInt() ?? 1,
    note: '${map['note'] ?? ''}',
    autoRenew: map['autoRenew'] as bool? ?? false,
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      (map['createdAt'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    ),
    // Older records have no volume keys: unknown, not zero.
    dataLimitGb: (map['dataLimitGb'] as num?)?.toDouble(),
    usedGb: (map['usedGb'] as num?)?.toDouble(),
    volumeUpdatedAt: map['volumeUpdatedAt'] is num
        ? DateTime.fromMillisecondsSinceEpoch(
            (map['volumeUpdatedAt'] as num).toInt(),
          )
        : null,
  );
}

/// ----- Saved plan (sales template) -----
enum PlanDurationUnit { day, month }

class Plan {
  final String id;
  final String name; // For example: 1 month, 50 GB.
  final double price;
  final String currency;
  final int durationValue;
  final PlanDurationUnit durationUnit;
  final String note;
  final bool archived;

  /// Optional total data volume of this plan, in GB. New sales and
  /// renewals inherit it as the subscription's limit; null = unknown /
  /// unlimited, never zero.
  final double? dataLimitGb;

  const Plan({
    required this.id,
    required this.name,
    this.price = 0,
    this.currency = 'IRT',
    this.durationValue = 1,
    this.durationUnit = PlanDurationUnit.month,
    this.note = '',
    this.archived = false,
    this.dataLimitGb,
  });

  int get durationDays =>
      durationUnit == PlanDurationUnit.day ? durationValue : durationValue * 30;

  /// Inclusive days this plan really covers when started on [start]:
  /// Jalali months are 29–31 days long, so a month plan is not always
  /// [durationDays] (which assumes 30-day months) long.
  int calendarDaysFrom(DateTime start) =>
      J.daysBetween(J.dateOnly(start), J.dateOnly(endFrom(start))) + 1;

  /// The unit word is translated on its own: the assembled phrase
  /// ("3 months") can never be a key, so translating the whole string
  /// used to silently render in English.
  String get durationLabel {
    final unit = durationUnit == PlanDurationUnit.month
        ? (durationValue == 1 ? 'month' : 'months')
        : (durationValue == 1 ? 'day' : 'days');
    return '${Fmt.number(durationValue)} ${unit.tr}';
  }

  /// Calculate the end date from the start date (months follow the Jalali calendar).
  DateTime endFrom(DateTime start) {
    final s = DateTime(start.year, start.month, start.day);
    if (durationUnit == PlanDurationUnit.day) {
      // Calendar days, not `Duration(days:)`: across a DST fall-back a
      // 24h Duration lands on the previous day and the period ends early.
      final end = J.addDays(s, durationValue - 1);
      return DateTime(end.year, end.month, end.day, 23, 59);
    }
    final e = J.addDays(J.addMonths(s, durationValue), -1);
    return DateTime(e.year, e.month, e.day, 23, 59);
  }

  Plan copyWith({
    String? name,
    double? price,
    String? currency,
    int? durationValue,
    PlanDurationUnit? durationUnit,
    String? note,
    bool? archived,
    Object? dataLimitGb = _unset,
  }) => Plan(
    id: id,
    name: name ?? this.name,
    price: price ?? this.price,
    currency: currency ?? this.currency,
    durationValue: durationValue ?? this.durationValue,
    durationUnit: durationUnit ?? this.durationUnit,
    note: note ?? this.note,
    archived: archived ?? this.archived,
    dataLimitGb: identical(dataLimitGb, _unset)
        ? this.dataLimitGb
        : (dataLimitGb as num?)?.toDouble(),
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'price': price,
    'currency': currency,
    'durationValue': durationValue,
    'durationUnit': durationUnit.name,
    'note': note,
    'archived': archived,
    'dataLimitGb': dataLimitGb,
  };

  factory Plan.fromMap(Map map) => Plan(
    id: '${map['id']}',
    name: '${map['name']}',
    price: (map['price'] as num?)?.toDouble() ?? 0,
    currency: '${map['currency'] ?? 'IRT'}',
    durationValue: (map['durationValue'] as num?)?.toInt() ?? 1,
    durationUnit: PlanDurationUnit.values.firstWhere(
      (u) => u.name == map['durationUnit'],
      orElse: () => PlanDurationUnit.month,
    ),
    note: '${map['note'] ?? ''}',
    archived: map['archived'] as bool? ?? false,
    dataLimitGb: (map['dataLimitGb'] as num?)?.toDouble(),
  );
}

/// ----- Transaction types -----
enum TxnKind {
  income, // Sale or income.
  expense, // Expense.
  receive, // Payment received from a customer (settlement).
  refund, // Refund to a customer: cash (credit=false) reduces revenue and
  // cash; debt cancellation (credit=true) reduces the receivable only.
  payablePayment, // Cash paid to settle a supplier/contact payable.
  adjustment, // Balance correction only: credit=true raises the contact
  // balance (more debtor), credit=false lowers it. No cash moves and it
  // is never income, expense, sale, refund, or a receipt — it exists so
  // a wrong balance can be fixed with an audit trail instead of by
  // inventing a sale or a payment that never happened.
}

extension TxnKindX on TxnKind {
  String get label => switch (this) {
    TxnKind.income => 'Sale / income',
    TxnKind.expense => 'Expense',
    TxnKind.receive => 'Customer payment',
    TxnKind.refund => 'Refund to customer',
    TxnKind.payablePayment => 'Payable settlement',
    TxnKind.adjustment => 'Balance adjustment',
  }.tr;

  String get shortLabel => switch (this) {
    TxnKind.income => 'Income',
    TxnKind.expense => 'Expense',
    TxnKind.receive => 'Receive',
    TxnKind.refund => 'Refund',
    TxnKind.payablePayment => 'Paid out',
    TxnKind.adjustment => 'Balance adjustment',
  }.tr;

  IconData get icon => switch (this) {
    TxnKind.income => Icons.trending_up_rounded,
    TxnKind.expense => Icons.trending_down_rounded,
    TxnKind.receive => Icons.call_received_rounded,
    TxnKind.refund => Icons.currency_exchange_rounded,
    TxnKind.payablePayment => Icons.payments_outlined,
    TxnKind.adjustment => Icons.tune_rounded,
  };


  bool get isProfitKind => this == TxnKind.income || this == TxnKind.expense;
}

/// ----- Transaction -----
class Txn {
  final String id;
  final TxnKind kind;
  final double amount;
  final String currency; // Transaction currency code.
  final double
  rateToBase; // Exchange rate to the base currency when recorded (snapshot).
  final DateTime date;
  final String? categoryId;
  final String? customerId;
  final String? subscriptionId;
  final bool
  credit; // For income/expense, true means charged to the customer’s account.
  // For an adjustment, true raises the balance and false lowers it.
  final TxnScope scope; // Business or personal (business profit includes business transactions only).
  final String note;
  final DateTime createdAt;

  const Txn({
    required this.id,
    required this.kind,
    required this.amount,
    this.currency = 'IRT',
    this.rateToBase = 1,
    required this.date,
    this.categoryId,
    this.customerId,
    this.subscriptionId,
    this.credit = false,
    this.scope = TxnScope.business,
    this.note = '',
    required this.createdAt,
  });

  /// Cash direction: +1 inflow, −1 outflow, 0 when no cash moves.
  ///
  /// This lives on the transaction, not the kind, because the same kind
  /// can be either: a cash sale is an inflow and a credit sale is not; a
  /// cash refund is an outflow and a debt-cancelling credit refund is not.
  int get cashDirection => switch (kind) {
    TxnKind.income => credit ? 0 : 1,
    TxnKind.receive => 1,
    TxnKind.expense => credit ? 0 : -1,
    TxnKind.refund => credit ? 0 : -1,
    TxnKind.payablePayment => -1,
    // A correction moves no cash in either direction; `credit` only
    // says which way the contact balance moves.
    TxnKind.adjustment => 0,
  };

  bool get isCash => cashDirection != 0;

  Txn copyWith({
    TxnKind? kind,
    double? amount,
    String? currency,
    double? rateToBase,
    DateTime? date,
    String? categoryId,
    String? customerId,
    String? subscriptionId,
    bool? credit,
    TxnScope? scope,
    String? note,
    bool clearCustomer = false,
    bool clearCategory = false,
    bool clearSubscription = false,
  }) => Txn(
    id: id,
    kind: kind ?? this.kind,
    amount: amount ?? this.amount,
    currency: currency ?? this.currency,
    rateToBase: rateToBase ?? this.rateToBase,
    date: date ?? this.date,
    categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
    customerId: clearCustomer ? null : (customerId ?? this.customerId),
    subscriptionId: clearSubscription
        ? null
        : (subscriptionId ?? this.subscriptionId),
    credit: credit ?? this.credit,
    scope: scope ?? this.scope,
    note: note ?? this.note,
    createdAt: createdAt,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'kind': kind.name,
    'amount': amount,
    'currency': currency,
    'rateToBase': rateToBase,
    'date': date.millisecondsSinceEpoch,
    'categoryId': categoryId,
    'customerId': customerId,
    'subscriptionId': subscriptionId,
    'credit': credit,
    'scope': scope.name,
    'note': note,
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  factory Txn.fromMap(Map map) => Txn(
    id: '${map['id']}',
    kind: TxnKind.values.firstWhere(
      (k) => k.name == map['kind'],
      orElse: () => TxnKind.income,
    ),
    amount: (map['amount'] as num?)?.toDouble() ?? 0,
    currency: '${map['currency'] ?? 'IRT'}',
    rateToBase: (map['rateToBase'] as num?)?.toDouble() ?? 1,
    date: DateTime.fromMillisecondsSinceEpoch((map['date'] as num).toInt()),
    categoryId: map['categoryId'] as String?,
    customerId: map['customerId'] as String?,
    subscriptionId: map['subscriptionId'] as String?,
    credit: map['credit'] as bool? ?? false,
    scope: TxnScope.values.firstWhere(
      (v) => v.name == map['scope'],
      orElse: () => TxnScope.business,
    ),
    note: '${map['note'] ?? ''}',
    createdAt: DateTime.fromMillisecondsSinceEpoch(
      (map['createdAt'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    ),
  );
}

/// ----- Subscription status -----
enum SubStatus { active, expiringSoon, expired }

extension SubStatusX on SubStatus {
  String get label => switch (this) {
    SubStatus.active => 'Active',
    SubStatus.expiringSoon => 'Expiring soon',
    SubStatus.expired => 'Expired',
  }.tr;

}

/// ============================================================
///  Personal finance
/// ============================================================

/// ----- Monthly category budget -----
class Budget {
  final String id;
  final String categoryId;
  final double limit; // Monthly limit in the base currency.
  final TxnScope scope;
  final bool enabled;

  const Budget({
    required this.id,
    required this.categoryId,
    required this.limit,
    this.scope = TxnScope.personal,
    this.enabled = true,
  });

  Budget copyWith({
    String? categoryId,
    double? limit,
    TxnScope? scope,
    bool? enabled,
  }) => Budget(
    id: id,
    categoryId: categoryId ?? this.categoryId,
    limit: limit ?? this.limit,
    scope: scope ?? this.scope,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'categoryId': categoryId,
    'limit': limit,
    'scope': scope.name,
    'enabled': enabled,
  };

  factory Budget.fromMap(Map map) => Budget(
    id: '${map['id']}',
    categoryId: '${map['categoryId'] ?? ''}',
    limit: (map['limit'] as num?)?.toDouble() ?? 0,
    scope: TxnScope.values.firstWhere(
      (v) => v.name == map['scope'],
      orElse: () => TxnScope.personal,
    ),
    enabled: map['enabled'] as bool? ?? true,
  );
}

/// Budget usage for the current month.
class BudgetUsage {
  final Budget budget;
  final String categoryName;
  final double spent;

  const BudgetUsage({
    required this.budget,
    required this.categoryName,
    required this.spent,
  });

  /// Usage ratio (0 to 1 and above).
  double get ratio => budget.limit <= 0 ? 0 : spent / budget.limit;

  double get remaining => budget.limit - spent;

  bool get isOver => spent > budget.limit;

  /// 0 = within limit, 1 = near limit, 2 = over limit.
  int get level => ratio >= 1 ? 2 : (ratio >= 0.8 ? 1 : 0);
}

/// ----- Recurring transaction (rent, internet, subscriptions, etc.) -----
enum RecurringPeriod { monthly, weekly, daily }

extension RecurringPeriodX on RecurringPeriod {
  String get label => switch (this) {
    RecurringPeriod.monthly => 'Monthly',
    RecurringPeriod.weekly => 'Weekly',
    RecurringPeriod.daily => 'Daily',
  }.tr;
}

class RecurringRule {
  final String id;
  final String title;
  final TxnKind kind;
  final TxnScope scope;
  final double amount;
  final String currency;
  final String? categoryId;
  final String? customerId;
  final String note;

  final RecurringPeriod period;

  /// Day of the Jalali month (1–31), used for monthly rules only.
  final int dayOfMonth;

  final DateTime startDate;
  final DateTime? endDate;
  final bool enabled;

  /// Last posting date (prevents duplicates).
  final DateTime? lastPosted;

  const RecurringRule({
    required this.id,
    required this.title,
    this.kind = TxnKind.expense,
    required this.amount,
    this.scope = TxnScope.personal,
    this.currency = 'IRT',
    this.categoryId,
    this.customerId,
    this.note = '',
    this.period = RecurringPeriod.monthly,
    this.dayOfMonth = 1,
    required this.startDate,
    this.endDate,
    this.enabled = true,
    this.lastPosted,
  });

  RecurringRule copyWith({
    String? title,
    TxnKind? kind,
    double? amount,
    TxnScope? scope,
    String? currency,
    String? categoryId,
    String? customerId,
    String? note,
    RecurringPeriod? period,
    int? dayOfMonth,
    DateTime? startDate,
    DateTime? endDate,
    bool? enabled,
    bool clearEndDate = false,
    DateTime? lastPosted,
    bool clearLastPosted = false,
    bool clearCategory = false,
    bool clearCustomer = false,
  }) => RecurringRule(
    id: id,
    title: title ?? this.title,
    kind: kind ?? this.kind,
    amount: amount ?? this.amount,
    scope: scope ?? this.scope,
    currency: currency ?? this.currency,
    categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
    customerId: clearCustomer ? null : (customerId ?? this.customerId),
    note: note ?? this.note,
    period: period ?? this.period,
    dayOfMonth: dayOfMonth ?? this.dayOfMonth,
    startDate: startDate ?? this.startDate,
    endDate: clearEndDate ? null : (endDate ?? this.endDate),
    enabled: enabled ?? this.enabled,
    lastPosted: clearLastPosted ? null : (lastPosted ?? this.lastPosted),
  );

  // ---------- Due-date calculations ----------
  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Number of days in a Jalali month.
  static int _monthLength(int y, int m) => Jalali(y, m).monthLength;

  /// Day of the month, clamped to the month length (for example, 31 → 29).
  int _dayIn(int y, int m) {
    final len = _monthLength(y, m);
    if (dayOfMonth < 1) return 1;
    return dayOfMonth > len ? len : dayOfMonth;
  }

  DateTime _advance(DateTime d) {
    switch (period) {
      case RecurringPeriod.daily:
        return _dateOnly(DateTime(d.year, d.month, d.day + 1));
      case RecurringPeriod.weekly:
        return _dateOnly(DateTime(d.year, d.month, d.day + 7));
      case RecurringPeriod.monthly:
        final j = Jalali.fromDateTime(d);
        var y = j.year;
        var m = j.month + 1;
        if (m > 12) {
          m = 1;
          y += 1;
        }
        return Jalali(y, m, _dayIn(y, m)).toDateTime();
    }
  }

  /// First occurrence, taking the selected day of the month into account.
  DateTime get _firstOccurrence {
    final start = _dateOnly(startDate);
    if (period != RecurringPeriod.monthly) return start;
    final j = Jalali.fromDateTime(start);
    final candidate = Jalali(
      j.year,
      j.month,
      _dayIn(j.year, j.month),
    ).toDateTime();
    return candidate.isBefore(start) ? _advance(start) : candidate;
  }

  /// First occurrence on or after [from] (never before the rule's own
  /// first occurrence).
  ///
  /// Jumps straight to [from] instead of walking every period since the
  /// start date: walking with a fixed guard meant a daily rule older than
  /// the guard (600 days) produced only already-posted dates and stopped
  /// posting for good. Daily and weekly rules align by calendar-day
  /// arithmetic (DST-safe), monthly rules by the Jalali month of [from].
  DateTime _firstOnOrAfter(DateTime from) {
    final first = _firstOccurrence;
    final target = _dateOnly(from);
    if (!target.isAfter(first)) return first;
    switch (period) {
      case RecurringPeriod.daily:
        return target;
      case RecurringPeriod.weekly:
        final days = J.daysBetween(first, target);
        final weeks = (days + 6) ~/ 7;
        return _dateOnly(
          DateTime(first.year, first.month, first.day + weeks * 7),
        );
      case RecurringPeriod.monthly:
        final j = Jalali.fromDateTime(target);
        final candidate = Jalali(
          j.year,
          j.month,
          _dayIn(j.year, j.month),
        ).toDateTime();
        return candidate.isBefore(target) ? _advance(candidate) : candidate;
    }
  }

  /// Occurrences of this rule from [from] (default: the start date)
  /// through [to]. [limit] caps how many dates are *returned*, never how
  /// far the rule may have progressed since its start date.
  List<DateTime> occurrencesUpTo(
    DateTime to, {
    DateTime? from,
    int limit = 600,
  }) {
    final out = <DateTime>[];
    final end = _dateOnly(to);
    final stop = endDate == null ? null : _dateOnly(endDate!);
    var cur = from == null ? _firstOccurrence : _firstOnOrAfter(from);
    while (!cur.isAfter(end) && out.length < limit) {
      if (stop != null && cur.isAfter(stop)) break;
      out.add(cur);
      cur = _advance(cur);
    }
    return out;
  }

  /// The day after [lastPosted] (or the start date): occurrences before
  /// it are already posted.
  DateTime get _pendingFrom {
    final last = lastPosted;
    if (last == null) return _dateOnly(startDate);
    return _dateOnly(DateTime(last.year, last.month, last.day + 1));
  }

  /// Due occurrences that have not yet been posted.
  ///
  /// A monthly rule posts at most once per Jalali month: moving its day
  /// of month (1 → 15) after the 1st was posted must not post the 15th
  /// of the same month again.
  List<DateTime> pendingDues(DateTime now) {
    if (!enabled) return const [];
    final dues = occurrencesUpTo(now, from: _pendingFrom);
    final last = lastPosted;
    if (period != RecurringPeriod.monthly || last == null) return dues;
    final lastMonth = Jalali.fromDateTime(last);
    return dues.where((d) {
      final j = Jalali.fromDateTime(d);
      return !(j.year == lastMonth.year && j.month == lastMonth.month);
    }).toList();
  }

  /// Next due date for display in the UI.
  ///
  /// Uses the same lower bound as [pendingDues]: occurrences already posted
  /// (up to and including [lastPosted]) are skipped, while an occurrence due
  /// today that has not been posted yet is reported as due today.
  DateTime? nextDue(DateTime now) {
    if (!enabled) return null;
    var from = _pendingFrom;
    final last = lastPosted;
    if (period == RecurringPeriod.monthly && last != null) {
      // Same once-per-month rule as [pendingDues].
      final j = Jalali.fromDateTime(last);
      final nextMonth = j.month == 12
          ? Jalali(j.year + 1, 1, 1)
          : Jalali(j.year, j.month + 1, 1);
      final monthStart = nextMonth.toDateTime();
      if (monthStart.isAfter(from)) from = monthStart;
    }
    final list = occurrencesUpTo(
      DateTime(now.year, now.month + 1, now.day),
      from: from,
      limit: 1,
    );
    return list.isEmpty ? null : list.first;
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'kind': kind.name,
    'amount': amount,
    'scope': scope.name,
    'currency': currency,
    'categoryId': categoryId,
    'customerId': customerId,
    'note': note,
    'period': period.name,
    'dayOfMonth': dayOfMonth,
    'startDate': startDate.millisecondsSinceEpoch,
    'endDate': endDate?.millisecondsSinceEpoch,
    'enabled': enabled,
    'lastPosted': lastPosted?.millisecondsSinceEpoch,
  };

  factory RecurringRule.fromMap(Map map) => RecurringRule(
    id: '${map['id']}',
    title: '${map['title'] ?? ''}',
    kind: TxnKind.values.firstWhere(
      (k) => k.name == map['kind'],
      orElse: () => TxnKind.expense,
    ),
    amount: (map['amount'] as num?)?.toDouble() ?? 0,
    scope: TxnScope.values.firstWhere(
      (v) => v.name == map['scope'],
      orElse: () => TxnScope.personal,
    ),
    currency: '${map['currency'] ?? 'IRT'}',
    categoryId: map['categoryId'] as String?,
    customerId: map['customerId'] as String?,
    note: '${map['note'] ?? ''}',
    period: RecurringPeriod.values.firstWhere(
      (p) => p.name == map['period'],
      orElse: () => RecurringPeriod.monthly,
    ),
    dayOfMonth: (map['dayOfMonth'] as num?)?.toInt() ?? 1,
    startDate: DateTime.fromMillisecondsSinceEpoch(
      (map['startDate'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    ),
    endDate: (map['endDate'] as num?) == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch((map['endDate'] as num).toInt()),
    enabled: map['enabled'] as bool? ?? true,
    lastPosted: (map['lastPosted'] as num?) == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(
            (map['lastPosted'] as num).toInt(),
          ),
  );
}

/// ----- Dashboard quick-entry button -----
class QuickExpense {
  final String id;
  final String label;

  /// If zero, ask for an amount when recording.
  final double amount;
  final TxnKind kind;
  final TxnScope scope;
  final String? categoryId;

  /// Icon code point (Icons.xxx.codePoint).
  final int iconCodePoint;
  final int sortOrder;

  const QuickExpense({
    required this.id,
    required this.label,
    this.amount = 0,
    this.kind = TxnKind.expense,
    this.scope = TxnScope.personal,
    this.categoryId,
    this.iconCodePoint = 0xe15b, // Icons.receipt_long_outlined
    this.sortOrder = 0,
  });

  bool get hasFixedAmount => amount > 0;

  QuickExpense copyWith({
    String? label,
    double? amount,
    TxnKind? kind,
    TxnScope? scope,
    String? categoryId,
    int? iconCodePoint,
    int? sortOrder,
    bool clearCategory = false,
  }) => QuickExpense(
    id: id,
    label: label ?? this.label,
    amount: amount ?? this.amount,
    kind: kind ?? this.kind,
    scope: scope ?? this.scope,
    categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
    iconCodePoint: iconCodePoint ?? this.iconCodePoint,
    sortOrder: sortOrder ?? this.sortOrder,
  );

  Map<String, dynamic> toMap() => {
    'id': id,
    'label': label,
    'amount': amount,
    'kind': kind.name,
    'scope': scope.name,
    'categoryId': categoryId,
    'iconCodePoint': iconCodePoint,
    'sortOrder': sortOrder,
  };

  factory QuickExpense.fromMap(Map map) => QuickExpense(
    id: '${map['id']}',
    label: '${map['label'] ?? ''}',
    amount: (map['amount'] as num?)?.toDouble() ?? 0,
    kind: TxnKind.values.firstWhere(
      (k) => k.name == map['kind'],
      orElse: () => TxnKind.expense,
    ),
    scope: TxnScope.values.firstWhere(
      (v) => v.name == map['scope'],
      orElse: () => TxnScope.personal,
    ),
    categoryId: map['categoryId'] as String?,
    iconCodePoint: (map['iconCodePoint'] as num?)?.toInt() ?? 0xe15b,
    sortOrder: (map['sortOrder'] as num?)?.toInt() ?? 0,
  );

  /// Default personal finance quick-entry buttons.
  static List<QuickExpense> defaults() => [
    QuickExpense(
      id: 'q_food',
      label: 'Food',
      iconCodePoint: 0xf0a6, // Icons.restaurant_outlined
      sortOrder: 0,
    ),
    QuickExpense(
      id: 'q_transport',
      label: 'Transport',
      iconCodePoint: 0xf8e9, // Icons.directions_bus_outlined
      sortOrder: 1,
    ),
    QuickExpense(
      id: 'q_market',
      label: 'Daily shopping',
      iconCodePoint: 0xf7bb, // Icons.shopping_bag_outlined
      sortOrder: 2,
    ),
    QuickExpense(
      id: 'q_bill',
      label: 'Bills',
      iconCodePoint: 0xf0ac, // Icons.receipt_outlined
      sortOrder: 3,
    ),
    QuickExpense(
      id: 'q_cafe',
      label: 'Cafe',
      iconCodePoint: 0xf0a8, // Icons.local_cafe_outlined
      sortOrder: 4,
    ),
    QuickExpense(
      id: 'q_health',
      label: 'Health',
      iconCodePoint: 0xf0ad, // Icons.local_hospital_outlined
      sortOrder: 5,
    ),
  ];
}
