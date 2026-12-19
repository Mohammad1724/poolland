import 'dart:convert';

import '../data/models.dart';
import 'jalali_utils.dart';

/// The `poolland://record-sales` deep-link contract.
///
/// Another app (the panel manager) hands poolland a batch of sales that
/// already happened on the panel:
///
///     poolland://record-sales?v=1&events=<base64url UTF-8 JSON array>
///
/// Each event is
/// `{event_id, kind, username, template_id, template_name, volume_gb,
/// duration_days, expiry_epoch_ms}` with `kind` either `purchase` or
/// `renewal` and the last four fields nullable.
///
/// Nothing in a link is ever recorded automatically. Parsing only
/// produces a confirmation queue; every event still goes through the
/// ordinary sale form, where the user checks the customer, the plan,
/// the amount, and the payment type before saving. A link is therefore
/// safe to receive from anywhere — the worst a crafted link can do is
/// open a queue the user closes again.
///
/// The batch is atomic: one malformed event rejects the whole link and
/// nothing is queued, so a sender bug surfaces as one clear message
/// instead of a silently partial import. Event ids are not consumed by
/// a rejected link, so fixing and re-sending the same link works.

enum RecordSaleKind { purchase, renewal }

/// One sale/renewal handed over by the link.
class RecordSaleEvent {
  const RecordSaleEvent({
    required this.eventId,
    required this.kind,
    required this.username,
    this.templateId,
    this.templateName = '',
    this.volumeGb,
    this.durationDays,
    this.expiryEpochMs,
  });

  /// Sender-side identity of this sale. The deduplication key: once an
  /// event is recorded, its id is remembered (capped, on-device) and
  /// the same link never records it twice.
  final String eventId;
  final RecordSaleKind kind;

  /// Panel username, exactly as sent (display form). Matching uses
  /// [normalizeRecordSaleUsername].
  final String username;
  final int? templateId;
  final String templateName;

  /// Total volume in GB; null means unlimited/unknown. A panel-style
  /// `0` is normalised to null by the parser.
  final double? volumeGb;

  /// Template length in days; null when unknown (or panel-style `0`).
  final int? durationDays;

  /// Panel expiry instant; null when unknown (or panel-style `0`).
  final int? expiryEpochMs;

  /// The expiry as a local calendar date, or null. The ledger works in
  /// whole days, so the time of day is dropped here, once.
  DateTime? get expiryDate => expiryEpochMs == null
      ? null
      : J.dateOnly(DateTime.fromMillisecondsSinceEpoch(expiryEpochMs!));

  /// The last day the panel user can still use the service. The panel
  /// expiry is an *instant* after which access stops, so an expiry at
  /// exactly 00:00 means the previous day was the last usable one; any
  /// later time of day leaves that day usable.
  DateTime? get lastUsableDay => expiryEpochMs == null
      ? null
      : J.dateOnly(DateTime.fromMillisecondsSinceEpoch(expiryEpochMs! - 1));

  /// Days this sale covers starting [today]: the stated duration, or
  /// the span to the expiry when no duration was sent. Null when
  /// neither is known (or the expiry is already past, which says
  /// nothing reliable about the template length).
  ///
  /// The span is counted like the panel counts it (expiry = now + N
  /// days gives N), not as inclusive calendar days: the old `+ 1` made a
  /// 30-day panel user read as 31 days, so no 1-month plan ever matched.
  int? effectiveDurationDays(DateTime today) {
    if (durationDays != null) return durationDays;
    final expiry = expiryDate;
    if (expiry == null) return null;
    final days = J.daysBetween(J.dateOnly(today), expiry);
    return days >= 1 ? days : null;
  }

  /// End date for a sale recorded on [today]: the panel's last usable
  /// day wins, then today + duration − 1 (inclusive days, like every
  /// other subscription in the ledger). With neither known, a one-month
  /// placeholder the user adjusts in the form.
  DateTime endDateFor(DateTime today) {
    final start = J.dateOnly(today);
    final last = lastUsableDay;
    if (last != null) return last.isBefore(start) ? start : last;
    final days = durationDays;
    if (days != null) return J.addDays(start, days - 1);
    return J.addDays(J.addMonths(start, 1), -1);
  }

  @override
  bool operator ==(Object other) =>
      other is RecordSaleEvent && other.eventId == eventId;

  @override
  int get hashCode => eventId.hashCode;
}

/// Why a link was refused. Each maps to one user-facing message; the
/// queue is never partially filled from a refused link.
enum RecordSalesParseError {
  /// Not a well-formed contract link, or an event breaks the schema.
  invalid,

  /// URI or payload beyond the size caps.
  tooLarge,

  /// More than [RecordSalesLink.maxEvents] events in one link.
  tooManyEvents,

  /// A well-formed link carrying zero events.
  empty,
}

class RecordSalesParseResult {
  const RecordSalesParseResult._({
    this.events = const [],
    this.duplicateIdsInPayload = 0,
    this.error,
  });

  final List<RecordSaleEvent> events;

  /// Repeated event ids inside the same payload (first one wins).
  final int duplicateIdsInPayload;
  final RecordSalesParseError? error;

  bool get isOk => error == null;
}

/// Parser for the contract URI. Pure and total: every input produces
/// either events or a [RecordSalesParseError], never a throw.
class RecordSalesLink {
  RecordSalesLink._();

  static const String scheme = 'poolland';
  static const String host = 'record-sales';
  static const int maxEvents = 50;

  /// 50 events of generous JSON are ~17k base64 characters; the caps
  /// leave ample headroom while keeping a hostile link from making the
  /// app decode megabytes on the UI thread.
  static const int maxUriLength = 70000;
  static const int maxPayloadLength = 65536;

  static const int _maxEventIdLength = 128;
  static const int _maxUsernameLength = 128;
  static const int _maxTemplateNameLength = 256;
  static const double _maxVolumeGb = 100000;
  static const int _maxDurationDays = 3650;

  /// Expiry bounds: before 2020 is a unit error (seconds sent as
  /// milliseconds lands in 1970), after 2100 is corruption — the same
  /// ceiling the backup validator uses.
  static const int _minExpiryEpochMs = 1577836800000; // 2020-01-01 UTC
  static const int _maxExpiryEpochMs = 4102444800000; // 2100-01-01 UTC

  static RecordSalesParseResult parse(String uriText) {
    if (uriText.length > maxUriLength) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.tooLarge,
      );
    }
    final Uri uri;
    try {
      uri = Uri.parse(uriText.trim());
    } on FormatException {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    if (uri.scheme != scheme ||
        uri.host != host ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        uri.hasFragment) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    final Map<String, List<String>> params;
    try {
      params = uri.queryParametersAll;
    } on FormatException {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    final versions = params['v'];
    final payloads = params['events'];
    if (versions == null ||
        versions.length != 1 ||
        versions.single != '1' ||
        payloads == null ||
        payloads.length != 1) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    final payload = payloads.single;
    if (payload.length > maxPayloadLength) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.tooLarge,
      );
    }
    final Object? decoded;
    try {
      final jsonText = utf8.decode(_decodeBase64Url(payload));
      // The contract nests two levels (array of flat objects). Refuse
      // pathological nesting before the JSON parser recurses into it.
      if (_jsonDepth(jsonText) > 8) {
        return const RecordSalesParseResult._(
          error: RecordSalesParseError.invalid,
        );
      }
      decoded = jsonDecode(jsonText);
    } on FormatException {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    if (decoded is! List) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.invalid,
      );
    }
    if (decoded.isEmpty) {
      return const RecordSalesParseResult._(error: RecordSalesParseError.empty);
    }
    if (decoded.length > maxEvents) {
      return const RecordSalesParseResult._(
        error: RecordSalesParseError.tooManyEvents,
      );
    }
    final events = <RecordSaleEvent>[];
    final seenIds = <String>{};
    var duplicates = 0;
    for (final raw in decoded) {
      final event = _parseEvent(raw);
      if (event == null) {
        // Atomic batch: one bad event refuses the whole link.
        return const RecordSalesParseResult._(
          error: RecordSalesParseError.invalid,
        );
      }
      if (!seenIds.add(event.eventId)) {
        duplicates++;
        continue;
      }
      events.add(event);
    }
    return RecordSalesParseResult._(
      events: events,
      duplicateIdsInPayload: duplicates,
    );
  }

  /// Deepest `[`/`{` nesting outside strings.
  static int _jsonDepth(String text) {
    var depth = 0;
    var deepest = 0;
    var inString = false;
    var escaped = false;
    for (final unit in text.codeUnits) {
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (unit == 0x5c) {
          escaped = true;
        } else if (unit == 0x22) {
          inString = false;
        }
        continue;
      }
      if (unit == 0x22) {
        inString = true;
      } else if (unit == 0x5b || unit == 0x7b) {
        depth++;
        if (depth > deepest) deepest = depth;
      } else if (unit == 0x5d || unit == 0x7d) {
        depth--;
      }
    }
    return deepest;
  }

  /// Strict base64url: URL-safe alphabet only, padding optional but
  /// only at the end. Standard-base64 `+`/`/` is refused rather than
  /// guessed at — in a query string `+` has already been decoded to a
  /// space by the time it reaches here, so accepting it could only
  /// mask a sender that is not speaking the contract.
  static List<int> _decodeBase64Url(String payload) {
    if (!RegExp(r'^[A-Za-z0-9_-]+={0,2}$').hasMatch(payload)) {
      throw const FormatException('not base64url');
    }
    final unpadded = payload.replaceAll('=', '');
    if (unpadded.length % 4 == 1) {
      throw const FormatException('not base64url');
    }
    final padded = unpadded.padRight(
      unpadded.length + ((4 - unpadded.length % 4) % 4),
      '=',
    );
    return base64Url.decode(padded);
  }

  static RecordSaleEvent? _parseEvent(Object? raw) {
    if (raw is! Map) return null;
    // Every contract key must be present (nullable ones included):
    // a missing key means the sender is not speaking v1, and guessing
    // a default for it would record a sale the panel never described.
    const requiredKeys = [
      'event_id',
      'kind',
      'username',
      'template_id',
      'template_name',
      'volume_gb',
      'duration_days',
      'expiry_epoch_ms',
    ];
    for (final key in requiredKeys) {
      if (!raw.containsKey(key)) return null;
    }

    final eventId = _cleanText(raw['event_id'], _maxEventIdLength);
    if (eventId == null || eventId.isEmpty) return null;

    final kind = switch (raw['kind']) {
      'purchase' => RecordSaleKind.purchase,
      'renewal' => RecordSaleKind.renewal,
      _ => null,
    };
    if (kind == null) return null;

    final username = _cleanText(raw['username'], _maxUsernameLength);
    if (username == null || username.isEmpty) return null;

    final templateId = _nullableInt(raw['template_id'], min: 0);
    if (templateId.invalid) return null;

    final templateName = _cleanText(
      raw['template_name'],
      _maxTemplateNameLength,
    );
    if (templateName == null) return null;

    final volume = _nullableVolume(raw['volume_gb']);
    if (volume.invalid) return null;

    final duration = _nullableInt(raw['duration_days'], min: 0);
    if (duration.invalid ||
        (duration.value != null && duration.value! > _maxDurationDays)) {
      return null;
    }

    final expiry = _nullableInt(raw['expiry_epoch_ms'], min: 0);
    if (expiry.invalid ||
        (expiry.value != null &&
            expiry.value != 0 &&
            (expiry.value! < _minExpiryEpochMs ||
                expiry.value! > _maxExpiryEpochMs))) {
      return null;
    }

    return RecordSaleEvent(
      eventId: eventId,
      kind: kind,
      username: username,
      templateId: templateId.value,
      templateName: templateName,
      volumeGb: volume.value,
      // Panel convention: 0 means "none" for volume, duration, and
      // expiry alike. Normalise it to the contract's null instead of
      // refusing a batch over a sender that passes panel values raw.
      durationDays: duration.value == 0 ? null : duration.value,
      expiryEpochMs: expiry.value == 0 ? null : expiry.value,
    );
  }

  /// Trimmed text with no control characters, or null when the value
  /// is not a string or is over [maxLength]. Usernames and template
  /// names are shown in the queue and prefilled into forms; a newline
  /// or NUL in one is a sender bug, not data.
  static String? _cleanText(Object? value, int maxLength) {
    if (value is! String) return null;
    final text = value.trim();
    if (text.length > maxLength) return null;
    for (final unit in text.codeUnits) {
      if (unit < 0x20 || unit == 0x7f) return null;
    }
    return text;
  }

  /// A nullable integer field. JSON `3` decodes as int and `3.0` as
  /// double; both are the same contract value, so an integral double
  /// is accepted and a fractional one refused.
  static ({int? value, bool invalid}) _nullableInt(
    Object? value, {
    required int min,
  }) {
    if (value == null) return (value: null, invalid: false);
    if (value is int) {
      return value < min
          ? (value: null, invalid: true)
          : (value: value, invalid: false);
    }
    if (value is double &&
        value.isFinite &&
        value == value.roundToDouble() &&
        value.abs() <= 9007199254740991) {
      final asInt = value.toInt();
      return asInt < min
          ? (value: null, invalid: true)
          : (value: asInt, invalid: false);
    }
    return (value: null, invalid: true);
  }

  static ({double? value, bool invalid}) _nullableVolume(Object? value) {
    if (value == null) return (value: null, invalid: false);
    if (value is! num || !value.isFinite) {
      return (value: null, invalid: true);
    }
    final volume = value.toDouble();
    if (volume < 0 || volume > _maxVolumeGb) {
      return (value: null, invalid: true);
    }
    return (value: volume == 0 ? null : volume, invalid: false);
  }
}

/// Normalise a panel username, a customer name, or a Telegram handle
/// for exact comparison: trim, drop one leading `@`, lowercase, fold
/// Arabic ي/ك/ة to Persian ی/ک/ه, fold Persian/Arabic digits to Latin,
/// strip tatweel and vowel marks, and collapse whitespace (ZWNJ
/// included). Nothing fuzzier than that — a near miss is a different
/// customer until the user says otherwise in the form.
String normalizeRecordSaleUsername(String value) {
  var text = value.trim();
  if (text.startsWith('@')) text = text.substring(1).trim();
  text = text.toLowerCase();
  const faDigits = '۰۱۲۳۴۵۶۷۸۹';
  const arDigits = '٠١٢٣٤٥٦٧٨٩';
  for (var i = 0; i < 10; i++) {
    text = text.replaceAll(faDigits[i], '$i').replaceAll(arDigits[i], '$i');
  }
  text = text
      .replaceAll('ي', 'ی')
      .replaceAll('ك', 'ک')
      .replaceAll('ة', 'ه')
      .replaceAll('ـ', '')
      .replaceAll(RegExp(r'[\u064B-\u0652\u0670]'), '')
      .replaceAll(RegExp(r'[\s\u200C\u200D]+'), ' ')
      .trim();
  return text;
}

enum RecordSaleCustomerMatchKind {
  /// Exactly one active customer matches.
  unique,

  /// Several active customers match; the user picks in the form.
  ambiguous,

  /// No customer matches; creating one is an explicit tap.
  missing,

  /// Only archived customers match; restoring one is an explicit tap.
  archivedOnly,
}

class RecordSaleCustomerMatch {
  const RecordSaleCustomerMatch({
    required this.kind,
    this.customer,
    this.matches = const [],
  });

  final RecordSaleCustomerMatchKind kind;

  /// The single match for [RecordSaleCustomerMatchKind.unique], and
  /// the single archived match when there is exactly one of those.
  final Customer? customer;

  /// Every match behind an ambiguous/archived result.
  final List<Customer> matches;
}

/// Match [event]'s username against customer names and Telegram
/// handles, exactly after [normalizeRecordSaleUsername]. A customer
/// matching on both fields is still one match.
RecordSaleCustomerMatch matchRecordSaleCustomer(
  RecordSaleEvent event,
  List<Customer> customers,
) {
  final needle = normalizeRecordSaleUsername(event.username);
  bool matches(Customer c) =>
      normalizeRecordSaleUsername(c.name) == needle ||
      (c.telegram.trim().isNotEmpty &&
          normalizeRecordSaleUsername(c.telegram) == needle);
  final active = customers.where((c) => !c.archived && matches(c)).toList();
  if (active.length == 1) {
    return RecordSaleCustomerMatch(
      kind: RecordSaleCustomerMatchKind.unique,
      customer: active.single,
      matches: active,
    );
  }
  if (active.length > 1) {
    return RecordSaleCustomerMatch(
      kind: RecordSaleCustomerMatchKind.ambiguous,
      matches: active,
    );
  }
  final archived = customers.where((c) => c.archived && matches(c)).toList();
  if (archived.isNotEmpty) {
    return RecordSaleCustomerMatch(
      kind: RecordSaleCustomerMatchKind.archivedOnly,
      customer: archived.length == 1 ? archived.single : null,
      matches: archived,
    );
  }
  return const RecordSaleCustomerMatch(
    kind: RecordSaleCustomerMatchKind.missing,
  );
}

class RecordSalePlanMatch {
  const RecordSalePlanMatch({this.plan, this.candidateCount = 0});

  /// Set only when exactly one active plan matches.
  final Plan? plan;

  /// How many active plans matched volume+duration (0, 1, or more).
  /// Above 1 the user selects in the form — the amount comes from a
  /// plan, so guessing between two prices is never acceptable.
  final int candidateCount;
}

/// Match [event] to a saved plan by exact volume + duration.
///
/// A plan's volume is its stored limit, or the volume its name states
/// (`۱ ماه، ۵۰ گیگ`) when no limit was stored — the same reading the
/// sale form prefills from. Null volume matches null volume
/// (unlimited). Duration is the event's, or the span to its expiry
/// when no duration was sent; with neither, nothing auto-matches.
RecordSalePlanMatch matchRecordSalePlan(
  RecordSaleEvent event,
  List<Plan> plans, {
  required DateTime today,
}) {
  final duration = event.effectiveDurationDays(today);
  if (duration == null) return const RecordSalePlanMatch();
  bool volumeMatches(Plan plan) {
    final planVolume = plan.dataLimitGb ?? planVolumeGbFromName(plan.name);
    final eventVolume = event.volumeGb;
    if (planVolume == null || eventVolume == null) {
      return planVolume == null && eventVolume == null;
    }
    // 1 MB of slack for float round-trips through the panel's JSON;
    // anything larger is a different plan.
    return (planVolume - eventVolume).abs() <= 0.001;
  }

  // A month plan is matched on both readings of its length: the
  // 30-days-per-month template convention panels use, and the real
  // Jalali calendar span from today (29–31 days per month). A duration
  // derived from an expiry instant can also be a day off either way
  // (time of day, time zone), so it gets ±1 day of slack.
  final fromExpiry = event.durationDays == null;
  bool durationMatches(Plan plan) {
    final lengths = {plan.durationDays, plan.calendarDaysFrom(today)};
    return lengths.any(
      (d) => fromExpiry ? (d - duration).abs() <= 1 : d == duration,
    );
  }

  final candidates = plans
      .where((p) => !p.archived && durationMatches(p) && volumeMatches(p))
      .toList();
  return RecordSalePlanMatch(
    plan: candidates.length == 1 ? candidates.single : null,
    candidateCount: candidates.length,
  );
}

/// Everything the sale form needs to open prefilled for one queued
/// event. Built by the queue page at tap time, so matching always
/// sees the latest customers/plans (an earlier event in the same
/// batch may have created the customer this one needs).
class RecordSalePrefill {
  const RecordSalePrefill({
    required this.event,
    required this.start,
    required this.end,
    required this.onSaved,
    required this.onUndo,
    this.customer,
    this.plan,
    this.customerAmbiguous = false,
  });

  final RecordSaleEvent event;
  final Customer? customer;
  final Plan? plan;
  final DateTime start;
  final DateTime end;

  /// Several customers matched the username; the form opens with no
  /// customer selected and says why.
  final bool customerAmbiguous;

  /// Called after the sale is saved, before the form closes: mark the
  /// event consumed and drop it from the queue. Throwing keeps the
  /// form open for a retry (the sale itself is idempotent).
  final Future<void> Function(Subscription sold) onSaved;

  /// Called when the user taps Undo on the saved sale: the event goes
  /// back to the queue, unconsumed, ready to record again.
  final Future<void> Function(Subscription sold) onUndo;

  /// The panel expiry is a fact, not a suggestion: picking a plan or
  /// moving the start date in the form must not recompute the end
  /// away from it. Without an expiry the end is a duration the plan
  /// selection may still refine.
  bool get fixedEnd => event.expiryEpochMs != null;
}
