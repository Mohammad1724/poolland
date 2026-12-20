import 'dart:async' show TimeoutException, Timer, Zone, unawaited;
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueNotifier, visibleForTesting;

import '../core/app_lock.dart';
import '../core/jalali_utils.dart';
import '../core/localization.dart';
import '../core/money.dart';
import '../core/notifications/notify.dart';
import '../core/sms/bank_rules.dart';
import '../core/sms/sms_models.dart';
import '../core/sms/sms_parser.dart';
import 'ledger.dart';
import 'models.dart';
import 'store.dart';

/// Sentinel distinguishing an omitted volume argument (inherit from
/// plan/previous period) from an explicit null (user cleared it).
const Object _volumeUnset = Object();

/// Outcome of a reset-renewal: the refreshed previous subscription,
/// its exact pre-reset snapshot, and only the money rows this
/// renewal created. Undo needs all three — deleting by subscription
/// id would also erase the previous period's money history, which
/// shares the same subscription id.
class ResetRenewalResult {
  const ResetRenewalResult({
    required this.subscription,
    required this.previous,
    required this.transactionIds,
  });

  final Subscription subscription;
  final Subscription previous;
  final List<String> transactionIds;
}

/// Opens the on-device ledger. Injectable so startup behaviour can be
/// tested without touching a real Hive database.
typedef RepositoryStoreOpener =
    Future<LocalStore> Function(StartupStageReporter onStage);

/// Quietly reports whether notifications may be posted. Injectable for
/// the same reason; production uses the notification plugin.
typedef NotificationPermissionProbe = Future<bool> Function();

/// Core app repository: keeps data in memory, stores it in Hive,
/// and notifies the UI of changes.
class AppRepository extends ChangeNotifier {
  LocalStore? _store;
  bool _ready = false;
  bool _disposed = false;

  /// Current startup stage id (`starting`, `hive-init`,
  /// `box:<name>`, `seeding`, `loading-data`, `ready`), shown on the
  /// loading screen so a stuck start names its exact wait point.
  final ValueNotifier<String> startupStage = ValueNotifier<String>(
    'starting',
  );

  /// Plain-field mirror of [startupStage]. The loading screen reads
  /// this on its own one-second ticker instead of trusting the
  /// notifier alone: on the user's phone the stage line stayed at
  /// the default label for 159 s while the ticker ran, so the
  /// diagnostic path must not depend on a single notification
  /// mechanism.
  String startupStageId = 'starting';

  /// How many startup attempts have been started (watchdog retries
  /// included), shown on the loading screen.
  int startupAttempts = 0;

  final RepositoryStoreOpener _storeOpener;
  final NotificationPermissionProbe _notificationPermissionProbe;
  final Duration _startupTimeout;
  final Duration _notificationProbeTimeout;

  /// The one in-flight (or completed) startup attempt. A timeout only
  /// bounds how long a caller waits — it never abandons or restarts
  /// the underlying Hive open, so retrying joins this same attempt
  /// instead of racing a second open against the first. Cleared only
  /// when the attempt itself fails, so a later retry can start fresh.
  Future<void>? _initAttempt;

  AppRepository({
    LocalStore? store,
    RepositoryStoreOpener? storeOpener,
    NotificationPermissionProbe? notificationPermissionProbe,
    Duration startupTimeout = const Duration(seconds: 30),
    Duration notificationProbeTimeout = const Duration(seconds: 5),
  }) : _store = store,
       _storeOpener =
           storeOpener ??
           ((onStage) => LocalStore.open(onStage: onStage)),
       _notificationPermissionProbe =
           notificationPermissionProbe ?? reminder.notificationsEnabled,
       _startupTimeout = startupTimeout,
       _notificationProbeTimeout = notificationProbeTimeout {
    if (store != null) {
      _loadFrom(store);
      _ready = true;
    }
  }

  bool get isReady => _ready;

  /// Test seam: become ready (data loaded, listeners notified)
  /// without completing any init future, reproducing a startup
  /// future that hangs after 'ready'.
  @visibleForTesting
  void markReadyForTest(LocalStore store) {
    _store = store;
    _loadFrom(store);
    _ready = true;
    _setStartupStage('ready');
    notifyListeners();
  }
  LocalStore get store => _store!;

  AppSettings settings = const AppSettings();
  List<Customer> customers = [];
  List<Subscription> subscriptions = [];
  List<Txn> transactions = [];
  List<Category> categories = [];
  List<Plan> plans = [];

  // ---- Personal finance ----
  List<Budget> budgets = [];
  List<RecurringRule> recurringRules = [];
  List<QuickExpense> quickExpenses = [];

  /// UI scope filter (null = all).
  TxnScope? scopeFilter = TxnScope.business;

  void setScopeFilter(TxnScope? scope) {
    if (scopeFilter == scope) return;
    scopeFilter = scope;
    notifyListeners();
  }

  // ---- Bank SMS ----
  //
  // On Android, inbox sync and optional arrival alerts are permission-gated.
  // Parsing and review stay on-device; the app never records a transaction
  // without user approval. Pasting a message remains available if SMS access
  // is declined.
  List<ParsedSms> smsSuggestions = [];
  List<SmsHistoryEntry> smsHistory = [];
  List<BankRule> smsRules = [];

  /// Whether the OS currently allows posting notifications. Tracked so the
  /// settings page never claims "notifications on" while Android is silently
  /// dropping them (restored backups used to look enabled without this).
  bool notificationPermissionGranted = true;

  /// Initialize the repository and open the database.
  ///
  /// Single-flight and bounded: concurrent calls and retries join the
  /// same attempt, and no caller waits longer than the startup
  /// timeout before getting a [TimeoutException] it can surface with
  /// a retry. The attempt itself is never cancelled by that timeout —
  /// Hive may still be opening in the background, and if it finishes,
  /// [isReady] flips and listeners are notified so the UI can recover
  /// on its own. Nothing here touches stored data beyond the normal
  /// open/seed path.
  Future<void> init({bool forceNewAttempt = false}) {
    if (forceNewAttempt && !_ready) {
      // Watchdog retry: abandon a wedged attempt instead of joining
      // it forever. Hive joins a same-name openBox to the attempt
      // already in flight, so the new attempt cannot race a second
      // open against the first or touch stored data; whichever
      // attempt finishes loading first wins, and loading twice from
      // the same store is idempotent.
      _initAttempt = null;
    }
    if (_initAttempt == null) {
      startupAttempts++;
      // Advance the stage synchronously, before any await: if the
      // loading screen still shows 'starting', init() itself was
      // never reached — a distinction the 1.7.35 screenshot could
      // not make.
      _setStartupStage('init-called');
    }
    final attempt = _initAttempt ??= _initOnce();
    // A genuinely failed attempt must not poison every later retry.
    // (A timed-out wait is not a failure: the attempt is still
    // pending then, and this handler does not run.)
    unawaited(
      attempt.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_initAttempt, attempt)) _initAttempt = null;
        },
      ),
    );
    return attempt.timeout(
      _startupTimeout,
      onTimeout: () => throw TimeoutException(
        'Opening the local database took too long '
        '(stage: ${startupStage.value}). '
        'Your data has not been changed.',
        _startupTimeout,
      ),
    );
  }

  Future<void> _initOnce() async {
    _store ??= await _storeOpener(_setStartupStage);
    _setStartupStage('loading-data');
    // Let the loading screen paint the stage (and its elapsed
    // counter tick) before the synchronous parse of every box.
    await Future<void>.delayed(Duration.zero);
    _loadFrom(_store!);
    _ready = true;
    _setStartupStage('ready');
    notifyListeners();
    // Non-essential from here: the ledger is usable, so neither the
    // notification-permission probe nor reminder re-arming may hold
    // startup hostage. Deferred past this future's completion, not
    // merely unawaited: calling them inline still runs their
    // synchronous prefixes before _initOnce returns, and a wedge
    // there would strand the init future after 'ready' — exactly
    // the 1.7.36 screenshot. Both report through notifyListeners.
    Timer(Duration.zero, () {
      if (_disposed) return;
      unawaited(
        refreshNotificationPermission().then<void>((_) {}, onError: (_) {}),
      );
      unawaited(reschedulePaymentPromises().then<void>((_) {}, onError: (_) {}));
    });
  }

  void _setStartupStage(String stage) {
    startupStageId = stage;
    // A late-finishing open may report after disposal.
    if (!_disposed) startupStage.value = stage;
  }

  @override
  void dispose() {
    _disposed = true;
    // startupStage is deliberately not disposed: a disposed
    // notifier freezes the loading screen's stage line at whatever
    // it last showed, which is exactly the failure being diagnosed.
    super.dispose();
  }

  T _readBox<T>(String box, T Function() read) {
    try {
      return read();
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
        StateError('Reading Hive box "$box" failed: $error'),
        stackTrace,
      );
    }
  }

  void _loadFrom(LocalStore s) {
    settings = _readBox('meta/settings', s.loadSettings);
    customers = _readBox(
      'customers',
      () => s.loadCustomers()..sort((a, b) => a.name.compareTo(b.name)),
    );
    subscriptions = _readBox(
      'subscriptions',
      () =>
          s.loadSubscriptions()..sort((a, b) => a.endDate.compareTo(b.endDate)),
    );
    transactions = _readBox(
      'transactions',
      () => s.loadTxns()..sort((a, b) => b.date.compareTo(a.date)),
    );
    categories = _readBox('categories', s.loadCategories);
    plans = _readBox('plans', s.loadPlans);
    _loadPinAttemptState(s);
    _recordSalesConsumedIds = s.loadRecordSalesConsumedIds().toSet();
    smsRules = _readBox('sms_rules', s.loadSmsRules);
    smsHistory = _readBox('sms_state_v2', s.loadSmsHistory);
    _scheduleSmsBodyPrune(s);
    budgets = _readBox('budgets', s.loadBudgets);
    recurringRules = _readBox('recurring', s.loadRecurring);
    quickExpenses = _readBox('quick_expenses', s.loadQuickExpenses);
    _syncGlobals();
  }

  void _syncGlobals() => Money.sync(settings);

  /// Pull-to-refresh: re-read the ledger from disk, so a manual pully always
  /// shows the freshest data.
  Future<void> refreshAll() async {
    await reload();
  }

  Future<void> reload() async {
    if (_store == null) return;
    _loadFrom(_store!);
    notifyListeners();
  }

  // ---------------- Quick accessors ----------------

  // Derived-data cache.
  //
  // Pages watch the whole repository and read these getters several times per
  // build, and each aggregation walks the entire ledger. Caching per data
  // version means every aggregation runs once per change instead of once per
  // access; [notifyListeners] bumps the version, and every mutation goes
  // through it, so cached values can never outlive the data they came from.
  int _version = 0;

  @override
  void notifyListeners() {
    // Background startup work (the notification probe, a late Hive
    // open) can finish after disposal; notifying then would throw.
    if (_disposed) return;
    _version++;
    super.notifyListeners();
  }

  int _cacheVersion = -1;
  List<Customer>? _activeCustomers;
  List<Plan>? _activePlans;
  Map<String, Customer>? _customersById;
  Map<String, Subscription>? _subscriptionsById;
  Map<String, Plan>? _plansById;
  Map<String, Category>? _categoriesById;
  Map<String, List<Subscription>>? _subsByCustomer;
  List<Txn>? _businessTxns;
  List<Txn>? _personalTxns;
  List<Txn>? _visibleTxns;
  Balances? _totals;
  double? _cashBalance;
  double? _futureNetCash;
  double? _personalNetCashToDate;
  int? _activeSubsCount;
  List<Subscription>? _alerts;
  Map<String, double>? _balancesMap;
  List<MapEntry<Customer, double>>? _debtors;
  List<MapEntry<Customer, double>>? _creditors;
  final Map<String, Summary> _summaryCache = {};
  final Map<String, List<MonthPoint>> _seriesCache = {};
  final Map<String, Map<String, double>> _byCategoryCache = {};

  /// The calendar day the cache was built on. Several aggregates
  /// (alerts, active count, today's cash balance) depend on "today", so
  /// an app left open past midnight must not keep yesterday's answers
  /// until the next edit.
  int _cacheDay = -1;

  static int _dayKey(DateTime d) => d.year * 10000 + d.month * 100 + d.day;

  /// Clears every cached aggregate when the data version has moved on
  /// or the calendar day has changed.
  void _syncCache() {
    final day = _dayKey(DateTime.now());
    if (_cacheVersion == _version && _cacheDay == day) return;
    _cacheVersion = _version;
    _cacheDay = day;
    _activeCustomers = null;
    _activePlans = null;
    _customersById = null;
    _subscriptionsById = null;
    _plansById = null;
    _categoriesById = null;
    _subsByCustomer = null;
    _businessTxns = null;
    _personalTxns = null;
    _visibleTxns = null;
    _totals = null;
    _cashBalance = null;
    _futureNetCash = null;
    _personalNetCashToDate = null;
    _activeSubsCount = null;
    _alerts = null;
    _balancesMap = null;
    _debtors = null;
    _creditors = null;
    _summaryCache.clear();
    _seriesCache.clear();
    _byCategoryCache.clear();
  }

  List<Customer> get activeCustomers {
    _syncCache();
    return _activeCustomers ??= customers.where((c) => !c.archived).toList();
  }

  List<Plan> get activePlans {
    _syncCache();
    return _activePlans ??= plans.where((p) => !p.archived).toList();
  }

  Customer? customerById(String? id) {
    if (id == null) return null;
    _syncCache();
    final map = _customersById ??= {for (final c in customers) c.id: c};
    return map[id];
  }

  String customerName(String? id) => customerById(id)?.name ?? 'No customer'.tr;

  Subscription? subscriptionById(String? id) {
    if (id == null) return null;
    _syncCache();
    final map = _subscriptionsById ??= {for (final s in subscriptions) s.id: s};
    return map[id];
  }

  Plan? planById(String? id) {
    if (id == null) return null;
    _syncCache();
    final map = _plansById ??= {for (final p in plans) p.id: p};
    return map[id];
  }

  Category? categoryById(String? id) {
    if (id == null) return null;
    _syncCache();
    final map = _categoriesById ??= {for (final c in categories) c.id: c};
    return map[id];
  }

  String categoryName(String? id) {
    final c = categoryById(id);
    if (c == null) return 'Uncategorized'.tr;
    final parent = c.parentId == null ? null : categoryById(c.parentId);
    // A subcategory named like its parent («سوپرمارکت › سوپرمارکت») reads
    // as a stutter; show the name once.
    if (parent == null || parent.name.trim() == c.name.trim()) {
      return c.name.tr;
    }
    return '${parent.name.tr} › ${c.name.tr}';
  }

  /// Categories or subcategories pinned as 1-tap shortcuts for a given
  /// direction and section.
  List<Category> shortcutCategories(
    TxnKind categoryKind, {
    TxnScope scope = TxnScope.business,
  }) =>
      categoriesOf(
          categoryKind,
          scope: scope,
        ).where((c) => c.isShortcut).toList()
        ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

  /// Categories used the most in real transactions, for preset chips:
  /// usage counts beat any hand-picked default because they follow the
  /// actual bookkeeping of this ledger.
  List<Category> topCategories(
    TxnKind categoryKind, {
    TxnScope? scope,
    int limit = 6,
  }) {
    final counts = <String, int>{};
    for (final t in transactions) {
      final id = t.categoryId;
      if (id == null) continue;
      if (scope != null && t.scope != scope) continue;
      final ck = t.kind == TxnKind.income || t.kind == TxnKind.receive
          ? TxnKind.income
          : TxnKind.expense;
      if (ck != categoryKind) continue;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final pool = categoriesOf(categoryKind, scope: scope);
    pool.sort((a, b) {
      final d = (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0);
      if (d != 0) return d;
      final p = (a.parentId == null ? 0 : 1).compareTo(
        b.parentId == null ? 0 : 1,
      );
      return p != 0 ? p : a.sortOrder.compareTo(b.sortOrder);
    });
    return pool.take(limit).toList();
  }

  /// Customers with the most transactions: the likely pick whenever a form
  /// or the SMS sheet asks "which contact?".
  List<Customer> topCustomers({int limit = 4}) {
    final counts = <String, int>{};
    for (final t in transactions) {
      final id = t.customerId;
      if (id == null) continue;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final list = customers.where((c) => (counts[c.id] ?? 0) > 0).toList();
    list.sort((a, b) => (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0));
    return list.take(limit).toList();
  }

  /// Newest distinct entries (same kind+category+contact+note+amount counts
  /// once), for "repeat a recent transaction" chips.
  List<Txn> recentDistinctTxns(int limit) {
    final seen = <String>{};
    final out = <Txn>[];
    for (final t in transactions) {
      // A balance correction is not a repeatable entry: offering it as a
      // one-tap preset would let a correction be cloned into a new one
      // without going through the adjustment sheet.
      if (t.kind == TxnKind.adjustment) continue;
      final key =
          '${t.kind.name}|${t.scope.name}|${t.categoryId}|${t.customerId}|'
          '${t.note}|${t.amount.round()}';
      if (seen.add(key)) out.add(t);
      if (out.length >= limit) break;
    }
    return out;
  }

  List<Category> categoriesOf(TxnKind kind, {TxnScope? scope}) => categories
      .where((c) => c.kind == kind && c.scope == (scope ?? TxnScope.business))
      .toList();

  List<Subscription> subsOfCustomer(String customerId) {
    _syncCache();
    final map = _subsByCustomer ??= () {
      final grouped = <String, List<Subscription>>{};
      // `subscriptions` is sorted ascending by `endDate`; iterating in reverse
      // builds each customer's list sorted descending by `endDate` in O(S).
      for (var i = subscriptions.length - 1; i >= 0; i--) {
        final s = subscriptions[i];
        (grouped[s.customerId] ??= <Subscription>[]).add(s);
      }
      return grouped;
    }();
    return map[customerId] ?? const <Subscription>[];
  }

  /// Non-superseded (current) subscriptions of [customerId] — excludes older
  /// renewals for a service plan that already has a newer subscription.
  List<Subscription> activeSubsOfCustomer(String customerId) {
    final subs = subsOfCustomer(customerId);
    if (subs.length <= 1) return subs;
    final superseded = Ledger.supersededIds(subs);
    final current = subs.where((s) => !superseded.contains(s.id)).toList();
    return current.isNotEmpty ? current : subs;
  }

  /// Returns the recorded bank SMS history entry linked to [txnId], if any.
  SmsHistoryEntry? smsHistoryForTxn(String txnId) {
    for (final entry in smsHistory) {
      if (entry.transactionId == txnId) return entry;
    }
    return null;
  }

  List<Txn> txnsOfCustomer(String customerId) =>
      Ledger.forCustomer(businessTxns, customerId);

  /// Contact balance in the base currency, with foreign-currency rows
  /// revalued at today's rates (see [Ledger.balanceBase]).
  double balanceOf(Customer c) =>
      balancesMap()[c.id] ??
      Ledger.customerBalance(c, businessTxns, rates: settings.currentRates);

  /// Effect of [t] on its contact's balance, on the same (revalued)
  /// basis as [balanceOf]. Statements must use this, not the snapshot
  /// [Ledger.balanceEffect], or their running balance would not add up to
  /// the balance shown everywhere else.
  double balanceEffectOf(Txn t) =>
      Ledger.balanceEffect(t, settings.currentRates);

  /// When [c]'s current debt began, on the same basis as [balanceOf].
  DateTime? debtSinceOf(Customer c) =>
      Ledger.debtSince(c, businessTxns, rates: settings.currentRates);

  /// Receivables and payables over **all** contacts, archived included:
  /// archiving hides a contact, it does not settle their balance.
  Balances get totals {
    _syncCache();
    return _totals ??= () {
      final map = balancesMap();
      double rec = 0, pay = 0;
      int dc = 0, cc = 0;
      for (final c in customers) {
        final b = map[c.id] ?? 0;
        if (b > 0.5) {
          rec += b;
          dc++;
        } else if (b < -0.5) {
          pay += -b;
          cc++;
        }
      }
      return Balances(
        receivable: rec,
        payable: pay,
        debtorsCount: dc,
        creditorsCount: cc,
      );
    }();
  }

  /// Transactions in a given scope (all scopes when null).
  List<Txn> scopeTxns(TxnScope? scope) {
    if (scope == null) return transactions;
    _syncCache();
    if (scope == TxnScope.business) return businessTxns;
    return _personalTxns ??= transactions
        .where((t) => t.scope == TxnScope.personal)
        .toList();
  }

  /// Business transactions — everything except personal transactions.
  /// All business calculations use this list so personal expenses
  /// do not distort VPN business profit.
  List<Txn> get businessTxns {
    _syncCache();
    return _businessTxns ??= transactions
        .where((t) => t.scope != TxnScope.personal)
        .toList();
  }

  Summary summary({DateTime? from, DateTime? to, TxnScope? scope}) {
    _syncCache();
    final key =
        '${from?.millisecondsSinceEpoch ?? '-'}|'
        '${to?.millisecondsSinceEpoch ?? '-'}|${scope?.name ?? '-'}';
    return _summaryCache.putIfAbsent(
      key,
      () =>
          Ledger.summarize(scopeTxns(scope), from: from, to: to, scope: scope),
    );
  }

  List<MonthPoint> series({int months = 6, TxnScope? scope}) {
    _syncCache();
    final key = '$months|${scope?.name ?? '-'}';
    return _seriesCache.putIfAbsent(
      key,
      () =>
          Ledger.monthlySeries(scopeTxns(scope), months: months, scope: scope),
    );
  }

  Map<String, double> byCategory({
    DateTime? from,
    DateTime? to,
    TxnKind? kind,
    TxnScope? scope,
  }) {
    _syncCache();
    final key =
        '${from?.millisecondsSinceEpoch ?? '-'}|'
        '${to?.millisecondsSinceEpoch ?? '-'}|'
        '${kind?.name ?? '-'}|${scope?.name ?? '-'}';
    return _byCategoryCache.putIfAbsent(
      key,
      () => Ledger.byCategory(
        scopeTxns(scope),
        categories,
        from: from,
        to: to,
        kind: kind,
        scope: scope,
      ),
    );
  }

  List<Subscription> get alerts {
    _syncCache();
    return _alerts ??= Ledger.alerts(
      subscriptions,
      reminderDays: settings.reminderDays,
    );
  }

  int get activeSubsCount {
    _syncCache();
    return _activeSubsCount ??= Ledger.activeCount(subscriptions);
  }

  Map<String, double> balancesMap() {
    _syncCache();
    return _balancesMap ??= Ledger.balancesByCustomer(
      customers,
      businessTxns,
      rates: settings.currentRates,
    );
  }

  /// Cash/bank balance **today** = opening balance + net business cash
  /// flow dated up to today.
  ///
  /// Future-dated entries (a renewal recorded ahead of its start, a
  /// scheduled expense) are not money in the till yet; counting them —
  /// the old behaviour — overstated the balance until their date arrived
  /// and then nothing visibly changed. They are reported separately in
  /// [futureNetCash] so the exclusion is transparent, not silent.
  /// Personal entries never touch this balance: the opening cash is the
  /// business float, and personal money has its own [personalNetCashToDate].
  double get cashBalance {
    _syncCache();
    return _cashBalance ??=
        settings.openingCash +
        summary(to: J.today, scope: TxnScope.business).netCash;
  }

  /// Net business cash flow dated after today — excluded from
  /// [cashBalance] until its date arrives.
  double get futureNetCash {
    _syncCache();
    return _futureNetCash ??= summary(
      from: J.addDays(J.today, 1),
      scope: TxnScope.business,
    ).netCash;
  }

  /// Net personal cash flow up to today. There is no personal opening
  /// balance in settings, so this is a flow total, not a balance — the UI
  /// labels it as such instead of presenting a period number as money
  /// currently held.
  double get personalNetCashToDate {
    _syncCache();
    return _personalNetCashToDate ??= summary(
      to: J.today,
      scope: TxnScope.personal,
    ).netCash;
  }

  /// Sorted list of debtors (contacts who owe us). Archived contacts are
  /// included so the list always adds up to [totals].
  List<MapEntry<Customer, double>> debtorsList() {
    _syncCache();
    return _debtors ??= () {
      final map = balancesMap();
      return customers
          .map((c) => MapEntry(c, map[c.id] ?? 0))
          .where((e) => e.value > 0.5)
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));
    }();
  }

  /// Sorted list of creditors (contacts we owe). Archived contacts are
  /// included so the list always adds up to [totals].
  List<MapEntry<Customer, double>> creditorsList() {
    _syncCache();
    return _creditors ??= () {
      final map = balancesMap();
      return customers
          .map((e) => MapEntry(e, map[e.id] ?? 0))
          .where((e) => e.value < -0.5)
          .toList()
        ..sort((a, b) => a.value.compareTo(b.value));
    }();
  }

  // ---------------- Customers ----------------
  Future<Customer> addCustomer({
    required String name,
    String phone = '',
    String telegram = '',
    String note = '',
    double openingBalance = 0,
    List<String> bankIdentifiers = const [],
  }) async {
    final c = Customer(
      id: LocalStore.newId(),
      name: name.trim(),
      phone: phone.trim(),
      telegram: telegram.trim(),
      note: note.trim(),
      openingBalance: openingBalance,
      createdAt: DateTime.now(),
      bankIdentifiers: bankIdentifiers,
    );
    await store.putCustomer(c);
    customers = [...customers, c]..sort((a, b) => a.name.compareTo(b.name));
    notifyListeners();
    return c;
  }

  Future<void> updateCustomer(Customer c) async {
    await store.putCustomer(c);
    final idx = customers.indexWhere((e) => e.id == c.id);
    if (idx >= 0) {
      customers = [...customers]
        ..[idx] = c
        ..sort((a, b) => a.name.compareTo(b.name));
    } else {
      customers = [...customers, c]..sort((a, b) => a.name.compareTo(b.name));
    }
    notifyListeners();
  }

  /// Stable notification id per customer for the payment-promise
  /// reminder (daily reminder uses 14040101, its test +1).
  static int promiseNotificationId(String customerId) =>
      15100000 + (customerId.hashCode.abs() % 900000);

  /// Record (or clear, with null) a payment promise and (re)schedule
  /// its 09:00 reminder on the promised day. Notification failure
  /// never blocks saving the promise itself.
  Future<void> setPaymentPromise(Customer c, DateTime? day) async {
    final updated = c.copyWith(
      paymentPromiseDate: day == null ? null : J.dateOnly(day),
    );
    await updateCustomer(updated);
    try {
      if (day == null) {
        await reminder.cancelOnce(promiseNotificationId(c.id));
      } else {
        await reminder.scheduleOnce(
          id: promiseNotificationId(c.id),
          day: day,
          title: AppLocalization.text(
            'Payment promise reminder',
            languageCode: settings.languageCode,
          ),
          body: AppLocalization.text(
            '{name} promised to pay {amount} today.',
            languageCode: settings.languageCode,
          ).replaceAll('{name}', c.name).replaceAll(
            '{amount}',
            Money.text(balanceOf(updated).abs()),
          ),
        );
      }
    } catch (_) {
      // The promise is saved; the in-app due badge still shows it.
    }
  }

  /// Re-arm future promise reminders after launch/restore (a reboot
  /// or reinstall drops scheduled notifications).
  Future<void> reschedulePaymentPromises() async {
    if (!reminder.supported) return;
    for (final c in customers) {
      final day = c.paymentPromiseDate;
      if (day == null || c.archived) continue;
      if (!J.dateOnly(day).isAfter(J.today)) continue;
      try {
        await reminder.scheduleOnce(
          id: promiseNotificationId(c.id),
          day: day,
          title: AppLocalization.text(
            'Payment promise reminder',
            languageCode: settings.languageCode,
          ),
          body: AppLocalization.text(
            '{name} promised to pay {amount} today.',
            languageCode: settings.languageCode,
          ).replaceAll('{name}', c.name).replaceAll(
            '{amount}',
            Money.text(balanceOf(c).abs()),
          ),
        );
      } catch (_) {}
    }
  }

  /// Undo a just-recorded sale/renewal: its subscription and every
  /// transaction the sale created go together (deleteSubscription
  /// alone would leave the money rows orphaned).
  Future<void> undoSale(String subscriptionId) async {
    for (final t in transactions.where(
      (t) => t.subscriptionId == subscriptionId,
    )) {
      await store.deleteTxn(t.id);
    }
    await store.deleteSubscription(subscriptionId);
    await reload();
  }

  // ---------------- Record-sales link deduplication ----------------

  /// Whether a `poolland://record-sales` event was already recorded.
  bool isRecordSaleConsumed(String eventId) =>
      _recordSalesConsumedIds.contains(eventId);

  /// Persist [eventId] as recorded. Called only after its sale has
  /// been saved — never on queueing, dismissing, or cancelling.
  Future<void> markRecordSaleConsumed(String eventId) async {
    _recordSalesConsumedIds =
        (await store.markRecordSalesConsumed(eventId)).toSet();
    notifyListeners();
  }

  /// Forget [eventId] again (its sale was undone).
  Future<void> unmarkRecordSaleConsumed(String eventId) async {
    _recordSalesConsumedIds =
        (await store.unmarkRecordSalesConsumed(eventId)).toSet();
    notifyListeners();
  }

  /// Everything [deleteCustomer] touches for contact [id], across **both**
  /// scopes (the contact's own list shows business rows only, so a
  /// confirmation built from it undercounted personal rows that are
  /// linked to the contact too).
  ({int transactions, int cashTransactions, int subscriptions})
  customerDeletionImpact(String id) {
    final subscriptionIds = subscriptions
        .where((s) => s.customerId == id)
        .map((s) => s.id)
        .toSet();
    final linked = transactions
        .where(
          (t) =>
              t.customerId == id || subscriptionIds.contains(t.subscriptionId),
        )
        .toList();
    return (
      transactions: linked.length,
      cashTransactions: linked.where((t) => t.isCash).length,
      subscriptions: subscriptionIds.length,
    );
  }

  /// Delete a contact and their subscriptions.
  ///
  /// By default ([withData] false) the contact's transactions are **kept
  /// and unlinked**: receipts, payments and expenses are real money that
  /// already moved, and deleting them silently rewrote the profit and
  /// cash of closed months. Pass [withData] true to delete the rows too
  /// (the old default). Archiving ([Customer.archived]) remains the way
  /// to hide a contact without touching history.
  ///
  /// Recurring rules that post for the contact are unlinked as well, and
  /// a pending payment-promise reminder is cancelled.
  Future<void> deleteCustomer(String id, {bool withData = false}) async {
    try {
      await reminder.cancelOnce(promiseNotificationId(id));
    } catch (_) {
      // The contact is deleted either way; a stale reminder is harmless.
    }
    for (final r in recurringRules.where((r) => r.customerId == id).toList()) {
      await store.putRecurring(r.copyWith(clearCustomer: true));
    }
    final subscriptionIds = subscriptions
        .where((s) => s.customerId == id)
        .map((s) => s.id)
        .toSet();
    for (final t in transactions.where(
      (t) => t.customerId == id || subscriptionIds.contains(t.subscriptionId),
    )) {
      if (withData) {
        await store.deleteTxn(t.id);
      } else {
        await store.putTxn(
          t.copyWith(
            clearCustomer: t.customerId == id,
            clearSubscription: subscriptionIds.contains(t.subscriptionId),
          ),
        );
      }
    }
    for (final subscriptionId in subscriptionIds) {
      await store.deleteSubscription(subscriptionId);
    }
    await store.deleteCustomer(id);
    await reload();
  }

  // ---------------- Subscriptions ----------------
  Future<Subscription> saveSubscription(Subscription s) async {
    await store.putSubscription(s);
    final idx = subscriptions.indexWhere((e) => e.id == s.id);
    if (idx >= 0) {
      subscriptions = [...subscriptions]
        ..[idx] = s
        ..sort((a, b) => a.endDate.compareTo(b.endDate));
    } else {
      subscriptions = [...subscriptions, s]
        ..sort((a, b) => a.endDate.compareTo(b.endDate));
    }
    notifyListeners();
    return s;
  }

  Future<void> deleteSubscription(String id) async {
    for (final txn in transactions.where((t) => t.subscriptionId == id)) {
      await store.putTxn(txn.copyWith(clearSubscription: true));
    }
    await store.deleteSubscription(id);
    await reload();
  }

  /// Deterministic record id for an idempotent operation, so a retry
  /// (double-tap, crash between writes, re-approving an SMS) lands on
  /// the same rows instead of creating duplicates.
  static String _operationRecordId(String operationId, String part) =>
      'op-${sha256.convert(utf8.encode('$operationId:$part'))}';

  /// Sales currently being written, by operation id. A concurrent call
  /// with the same id joins the in-flight write instead of racing it.
  final Map<String, Future<Subscription>> _salesInFlight = {};

  /// Record a subscription sale, including income and any immediate payment.
  ///
  /// [start]/[end] are the subscription period. The money rows are
  /// dated [saleDate] (default today, the day the sale is recorded):
  /// renewing early starts the new period after the old expiry, but
  /// the charge and any payment happened today — dating them at the
  /// future period start put today's renewal on a future day in the
  /// transactions list (user screenshot, 27 Azar sale dated 30 Azar).
  ///
  /// Pass a stable [operationId] (one per form instance / per SMS) to
  /// make the sale idempotent: repeating the call with the same id
  /// returns the original subscription and writes only the records a
  /// crashed first attempt failed to reach — never a second sale.
  /// Without an id every call is a new sale, as before.
  Future<Subscription> sellSubscription({
    required Customer customer,
    Plan? plan,
    required String title,
    required double price,
    required String currencyCode,
    required DateTime start,
    required DateTime end,
    DateTime? saleDate,
    double received = 0,
    String? receiveCurrency,
    bool autoRenew = false,
    String note = '',
    String? categoryId,
    int deviceCount = 1,
    Object? dataLimitGb = _volumeUnset,
    Object? usedGb = _volumeUnset,
    String? operationId,
  }) {
    if (operationId == null) {
      return _sellSubscription(
        customer: customer,
        plan: plan,
        title: title,
        price: price,
        currencyCode: currencyCode,
        start: start,
        end: end,
        saleDate: saleDate,
        received: received,
        receiveCurrency: receiveCurrency,
        autoRenew: autoRenew,
        note: note,
        categoryId: categoryId,
        deviceCount: deviceCount,
        dataLimitGb: dataLimitGb,
        usedGb: usedGb,
      );
    }
    final inFlight = _salesInFlight[operationId];
    if (inFlight != null) return inFlight;
    final future = _sellSubscription(
      customer: customer,
      plan: plan,
      title: title,
      price: price,
      currencyCode: currencyCode,
      start: start,
      end: end,
      saleDate: saleDate,
      received: received,
      receiveCurrency: receiveCurrency,
      autoRenew: autoRenew,
      note: note,
      categoryId: categoryId,
      deviceCount: deviceCount,
      dataLimitGb: dataLimitGb,
      usedGb: usedGb,
      operationId: operationId,
    );
    _salesInFlight[operationId] = future;
    // Keep the map bounded to in-flight work; the deterministic ids on
    // disk are the durable idempotency record.
    future.then<void>(
      (_) {
        _salesInFlight.remove(operationId);
      },
      onError: (_) {
        _salesInFlight.remove(operationId);
      },
    );
    return future;
  }

  Future<Subscription> _sellSubscription({
    required Customer customer,
    Plan? plan,
    required String title,
    required double price,
    required String currencyCode,
    required DateTime start,
    required DateTime end,
    DateTime? saleDate,
    double received = 0,
    String? receiveCurrency,
    bool autoRenew = false,
    String note = '',
    String? categoryId,
    int deviceCount = 1,
    Object? dataLimitGb = _volumeUnset,
    Object? usedGb = _volumeUnset,
    String? operationId,
  }) async {
    // Validate every currency before the first write, so an unknown
    // code cannot leave a subscription without its money rows.
    if (price > 0) _rateOf(currencyCode);
    if (received > 0) _rateOf(receiveCurrency ?? currencyCode);
    final moneyDate = J.dateOnly(saleDate ?? J.today);
    final saleCategoryId = (categoryId == null || categoryId.isEmpty)
        ? defaultIncomeCategoryId
        : categoryId;
    final subscriptionId = operationId == null
        ? LocalStore.newId()
        : _operationRecordId(operationId, 'subscription');
    // A previous attempt with this operation id may have written some
    // or all of the records before dying. Reuse what is on disk and
    // only fill the gaps.
    final existingRaw = store.subscriptions.get(subscriptionId);
    final s = existingRaw is Map
        ? Subscription.fromMap(Map<String, dynamic>.from(existingRaw))
        : Subscription(
            id: subscriptionId,
            customerId: customer.id,
            planId: plan?.id,
            planName: title,
            startDate: J.dateOnly(start),
            endDate: J.dateOnly(end),
            amount: price,
            currency: currencyCode,
            deviceCount: deviceCount,
            note: note,
            autoRenew: autoRenew,
            createdAt: DateTime.now(),
            // Omitted limit inherits the plan's; an explicit null is
            // the user clearing the field and stays unknown. Used
            // volume starts unknown unless the form entered it.
            dataLimitGb: identical(dataLimitGb, _volumeUnset)
                ? plan?.dataLimitGb
                : (dataLimitGb as num?)?.toDouble(),
            usedGb: identical(usedGb, _volumeUnset)
                ? null
                : (usedGb as num?)?.toDouble(),
            volumeUpdatedAt:
                !identical(usedGb, _volumeUnset) && usedGb != null
                ? DateTime.now()
                : null,
          );
    if (existingRaw == null) await store.putSubscription(s);

    Future<void> putTxnIfAbsent(Txn txn) async {
      if (!store.transactions.containsKey(txn.id)) {
        await store.putTxn(txn);
      }
    }

    if (price > 0) {
      await putTxnIfAbsent(
        Txn(
          id: operationId == null
              ? LocalStore.newId()
              : _operationRecordId(operationId, 'income'),
          kind: TxnKind.income,
          amount: price,
          currency: currencyCode,
          rateToBase: _rateOf(currencyCode),
          date: moneyDate,
          categoryId: saleCategoryId,
          customerId: customer.id,
          subscriptionId: s.id,
          credit: true, // The full amount is charged to the customer’s balance.
          note: note.isEmpty
              ? 'Sale: {plan}'.trArgs({'plan': title.tr})
              : note,
          createdAt: DateTime.now(),
        ),
      );
    }

    final cur = receiveCurrency ?? currencyCode;
    if (received > 0) {
      await putTxnIfAbsent(
        Txn(
          id: operationId == null
              ? LocalStore.newId()
              : _operationRecordId(operationId, 'receive'),
          kind: TxnKind.receive,
          amount: received,
          currency: cur,
          rateToBase: _rateOf(cur),
          date: moneyDate,
          categoryId: saleCategoryId,
          customerId: customer.id,
          subscriptionId: s.id,
          note: 'Payment for {plan}'.trArgs({'plan': title.tr}),
          createdAt: DateTime.now(),
        ),
      );
    }

    await reload();
    // Return the on-disk record (the original, on a retry).
    return subscriptionById(s.id) ?? s;
  }

  /// Renew a subscription, starting the new one the day after the previous end date.
  ///
  /// [operationId] is forwarded to [sellSubscription]; note the start
  /// date is derived from [old], so a retry with the same id and the
  /// same [old] deterministically reproduces — and reuses — the first
  /// renewal instead of stacking another period.
  Future<Subscription> renewSubscription(
    Subscription old, {
    int? months,
    double? price,
    double? received,
    String? currencyCode,
    String? receiveCurrency,
    DateTime? start,
    DateTime? saleDate,
    String? categoryId,
    String? note,
    Object? dataLimitGb = _volumeUnset,
    Object? usedGb = _volumeUnset,
    String? operationId,
  }) async {
    final customer = customerById(old.customerId);
    if (customer == null) throw StateError('Customer not found');
    final plan = planById(old.planId);
    final nextDay = J.addDays(old.endDate, 1);
    final today = J.today;
    final startDate = start ?? (nextDay.isBefore(today) ? today : nextDay);
    final end = plan != null
        ? plan.endFrom(startDate)
        : J.addDays(J.addMonths(startDate, months ?? 1), -1);
    final customNote = note?.trim() ?? '';
    return sellSubscription(
      customer: customer,
      plan: plan,
      title: old.planName,
      price: price ?? old.amount,
      currencyCode: currencyCode ?? old.currency,
      start: startDate,
      end: end,
      saleDate: saleDate,
      received: received ?? 0,
      receiveCurrency: receiveCurrency ?? currencyCode ?? old.currency,
      autoRenew: old.autoRenew,
      note: customNote.isNotEmpty
          ? customNote
          : 'Renewal: {plan}'.trArgs({'plan': old.planName.tr}),
      categoryId: categoryId,
      deviceCount: old.deviceCount,
      // A renewal starts a fresh volume period: the limit carries over
      // from the old subscription (then the plan), used resets to
      // unknown unless the caller entered a value.
      dataLimitGb: identical(dataLimitGb, _volumeUnset)
          ? (old.dataLimitGb ?? plan?.dataLimitGb)
          : dataLimitGb,
      usedGb: usedGb,
      operationId: operationId,
    );
  }

  /// Renew by resetting the previous subscription in place: same
  /// record/id, used volume back to 0, period restarted at
  /// [start]/[end] from the form (today + duration when the toggle
  /// was switched on). No second subscription is created. The money
  /// rows are dated [saleDate] (today) exactly like a normal sale,
  /// cash/credit/partial included.
  ///
  /// Idempotent under [operationId]: the money rows get deterministic
  /// ids and are only filled in when missing, and refreshing the
  /// subscription with the same values is a no-op, so a retry after
  /// a crash between writes never records the renewal twice. The
  /// caller passes the original [previous] snapshot, which Undo
  /// restores exactly.
  Future<ResetRenewalResult> resetRenewSubscription({
    required Subscription previous,
    Plan? plan,
    required String title,
    required double price,
    required String currencyCode,
    required DateTime start,
    required DateTime end,
    DateTime? saleDate,
    double received = 0,
    String? receiveCurrency,
    bool autoRenew = false,
    String note = '',
    String? categoryId,
    Object? dataLimitGb = _volumeUnset,
    required String operationId,
  }) async {
    final inFlight = _salesInFlight[operationId];
    if (inFlight != null) {
      final sub = await inFlight;
      return ResetRenewalResult(
        subscription: sub,
        previous: previous,
        transactionIds: _resetRenewalTxnIds(operationId),
      );
    }
    final future = _resetRenewSubscription(
      previous: previous,
      plan: plan,
      title: title,
      price: price,
      currencyCode: currencyCode,
      start: start,
      end: end,
      saleDate: saleDate,
      received: received,
      receiveCurrency: receiveCurrency,
      autoRenew: autoRenew,
      note: note,
      categoryId: categoryId,
      dataLimitGb: dataLimitGb,
      operationId: operationId,
    );
    _salesInFlight[operationId] = future.then((r) => r.subscription);
    future.then<void>(
      (_) => _salesInFlight.remove(operationId),
      onError: (_) => _salesInFlight.remove(operationId),
    );
    return future;
  }

  List<String> _resetRenewalTxnIds(String operationId) => [
    _operationRecordId(operationId, 'income'),
    _operationRecordId(operationId, 'receive'),
  ];

  Future<ResetRenewalResult> _resetRenewSubscription({
    required Subscription previous,
    Plan? plan,
    required String title,
    required double price,
    required String currencyCode,
    required DateTime start,
    required DateTime end,
    DateTime? saleDate,
    double received = 0,
    String? receiveCurrency,
    bool autoRenew = false,
    String note = '',
    String? categoryId,
    Object? dataLimitGb = _volumeUnset,
    required String operationId,
  }) async {
    if (price > 0) _rateOf(currencyCode);
    if (received > 0) _rateOf(receiveCurrency ?? currencyCode);
    final moneyDate = J.dateOnly(saleDate ?? J.today);
    final saleCategoryId = (categoryId == null || categoryId.isEmpty)
        ? defaultIncomeCategoryId
        : categoryId;
    final refreshed = Subscription(
      id: previous.id,
      customerId: previous.customerId,
      planId: plan?.id ?? previous.planId,
      planName: title,
      startDate: J.dateOnly(start),
      endDate: J.dateOnly(end),
      amount: price,
      currency: currencyCode,
      deviceCount: previous.deviceCount,
      note: note,
      autoRenew: autoRenew,
      createdAt: previous.createdAt,
      dataLimitGb: identical(dataLimitGb, _volumeUnset)
          ? (previous.dataLimitGb ?? plan?.dataLimitGb)
          : (dataLimitGb as num?)?.toDouble(),
      // The whole point of the reset: used volume starts at 0,
      // explicitly recorded — not unknown.
      usedGb: 0,
      volumeUpdatedAt: DateTime.now(),
    );
    await store.putSubscription(refreshed);

    Future<void> putTxnIfAbsent(Txn txn) async {
      if (!store.transactions.containsKey(txn.id)) {
        await store.putTxn(txn);
      }
    }

    final txnIds = _resetRenewalTxnIds(operationId);
    if (price > 0) {
      await putTxnIfAbsent(
        Txn(
          id: txnIds[0],
          kind: TxnKind.income,
          amount: price,
          currency: currencyCode,
          rateToBase: _rateOf(currencyCode),
          date: moneyDate,
          categoryId: saleCategoryId,
          customerId: previous.customerId,
          subscriptionId: previous.id,
          credit: true,
          note: note.isEmpty
              ? 'Renewal: {plan}'.trArgs({'plan': title.tr})
              : note,
          createdAt: DateTime.now(),
        ),
      );
    }
    final cur = receiveCurrency ?? currencyCode;
    if (received > 0) {
      await putTxnIfAbsent(
        Txn(
          id: txnIds[1],
          kind: TxnKind.receive,
          amount: received,
          currency: cur,
          rateToBase: _rateOf(cur),
          date: moneyDate,
          categoryId: saleCategoryId,
          customerId: previous.customerId,
          subscriptionId: previous.id,
          note: 'Payment for {plan}'.trArgs({'plan': title.tr}),
          createdAt: DateTime.now(),
        ),
      );
    }
    await reload();
    return ResetRenewalResult(
      subscription: subscriptionById(previous.id) ?? refreshed,
      previous: previous,
      transactionIds: txnIds,
    );
  }

  /// Undo a reset-renewal: remove only the money rows it created
  /// and restore the previous subscription exactly as it was
  /// (period, used volume, amount, note — everything).
  Future<void> undoResetRenewal(ResetRenewalResult result) async {
    for (final id in result.transactionIds) {
      await store.deleteTxn(id);
    }
    await store.putSubscription(result.previous);
    await reload();
  }

  String? get defaultIncomeCategoryId => defaultCategoryId(TxnKind.income);

  String? get defaultExpenseCategoryId => defaultCategoryId(TxnKind.expense);

  /// First suitable category for a transaction type and scope.
  String? defaultCategoryId(
    TxnKind kind, {
    TxnScope scope = TxnScope.business,
  }) {
    final list = categoriesOf(kind, scope: scope);
    if (list.isEmpty) return null;
    if (kind == TxnKind.income) {
      for (final c in list) {
        if (c.name.toLowerCase().contains('subscription')) return c.id;
      }
    }
    return list
        .firstWhere((c) => c.parentId == null, orElse: () => list.first)
        .id;
  }

  // ---------------- Transactions ----------------
  Txn buildTxn({
    required TxnKind kind,
    required double amount,
    required String currency,
    TxnScope scope = TxnScope.business,
    required DateTime date,
    String? categoryId,
    String? customerId,
    String? subscriptionId,
    bool credit = false,
    String note = '',
  }) => Txn(
    id: LocalStore.newId(),
    kind: kind,
    amount: amount,
    currency: currency,
    rateToBase: _rateOf(currency),
    date: date,
    categoryId: categoryId,
    customerId: customerId,
    subscriptionId: subscriptionId,
    credit: credit,
    note: note,
    scope: scope,
    createdAt: DateTime.now(),
  );

  /// Today's rate of [code] for a **write**. Throws [ArgumentError] for
  /// a currency that is not defined in settings: the display fallback of
  /// [AppSettings.currency] would book it at the first currency's rate
  /// (Toman, 1), turning €100 into 100 Toman.
  double _rateOf(String code) {
    final def = settings.currencyOrNull(code);
    if (def == null) {
      throw ArgumentError.value(
        code,
        'currency',
        'Currency is not defined in settings; add it with a rate first',
      );
    }
    return def.rateToBase;
  }

  /// A new or changed row must be in a defined currency. An existing
  /// row that keeps its (legacy, since-removed) currency unchanged is
  /// allowed through with its recorded snapshot rate, so it can still be
  /// edited or re-categorised.
  void _checkTxnCurrency(Txn t) {
    if (settings.hasCurrency(t.currency)) return;
    final stored = store.transactions.get(t.id);
    if (stored is Map && stored['currency'] == t.currency) return;
    _rateOf(t.currency);
  }

  Future<Txn> addTxn(Txn t) async {
    _checkTxnCurrency(t);
    await store.putTxn(t);
    transactions = [...transactions, t]
      ..sort((a, b) => b.date.compareTo(a.date));
    notifyListeners();
    return t;
  }

  /// Records several transactions in one store write and one
  /// notification, e.g. a credit sale together with the cash received
  /// with it: either both are saved or neither is.
  Future<List<Txn>> addTxns(List<Txn> txns) async {
    if (txns.isEmpty) return txns;
    await store.transactions.putAll({for (final t in txns) t.id: t.toMap()});
    transactions = [...transactions, ...txns]
      ..sort((a, b) => b.date.compareTo(a.date));
    notifyListeners();
    return txns;
  }

  Future<void> updateTxn(Txn t) async {
    _checkTxnCurrency(t);
    await store.putTxn(t);
    // Saving a legacy refund from its edit page is the review the
    // migration asked for: the user has confirmed cash vs debt
    // cancellation, so it leaves the review list.
    await store.clearLegacyRefundReview(t.id);
    final idx = transactions.indexWhere((e) => e.id == t.id);
    if (idx >= 0) {
      transactions = [...transactions]
        ..[idx] = t
        ..sort((a, b) => b.date.compareTo(a.date));
    } else {
      transactions = [...transactions, t]
        ..sort((a, b) => b.date.compareTo(a.date));
    }
    notifyListeners();
  }

  Future<void> deleteTxn(String id) async {
    await store.deleteTxn(id);
    await store.clearLegacyRefundReview(id);
    transactions = transactions.where((t) => t.id != id).toList();
    notifyListeners();
  }

  /// Correct [customer]'s balance to [targetBalance] (base currency,
  /// positive = debtor, negative = creditor) by recording one
  /// [TxnKind.adjustment] entry for the difference.
  ///
  /// This is the audit-safe way to fix a wrong balance: the correction
  /// is a visible, dated, deletable row in the customer's history, and
  /// because an adjustment is neither income nor expense nor cash, it
  /// cannot distort profit, sales, category, or cash reports. Deleting
  /// the returned entry restores the previous balance exactly.
  ///
  /// Returns null (and records nothing) when the balance already
  /// matches the target within half a base unit — the same threshold
  /// the debtor/creditor lists use for "settled" — or when the target
  /// is not a finite number.
  Future<Txn?> adjustCustomerBalance(
    Customer customer,
    double targetBalance, {
    String note = '',
  }) async {
    if (!targetBalance.isFinite) return null;
    final diff = targetBalance - balanceOf(customer);
    if (diff.abs() < 0.5) return null;
    final now = DateTime.now();
    final trimmed = note.trim();
    return addTxn(
      Txn(
        id: LocalStore.newId(),
        kind: TxnKind.adjustment,
        amount: diff.abs(),
        currency: settings.baseCurrency,
        rateToBase: settings.base.rateToBase,
        date: now,
        categoryId: null,
        customerId: customer.id,
        // Direction lives in `credit`: true raises the balance (more
        // debtor), false lowers it. See Ledger.balanceEffect.
        credit: diff > 0,
        scope: TxnScope.business,
        // Stored as the English key like other generated notes, so the
        // tile/PDF can translate the prefix and keep the user's words.
        note: trimmed.isEmpty
            ? 'Balance adjustment'
            : 'Balance adjustment: $trimmed',
        createdAt: now,
      ),
    );
  }

  // ================= Personal finance =================

  /// Current Jalali month range (for budgets and monthly charts).
  static DateTimeRangeOfMonth monthOf(DateTime d) {
    final j = J.of(d);
    final start = J.toDate(j.year, j.month, 1);
    final end = J.endOfDay(J.addDays(J.addMonths(start, 1), -1));
    return DateTimeRangeOfMonth(
      start: start,
      end: end,
      year: j.year,
      month: j.month,
    );
  }

  /// Usage for all enabled budgets in the current month.
  List<BudgetUsage> budgetUsages({DateTime? now}) {
    final range = monthOf(now ?? DateTime.now());
    return budgets.where((b) => b.enabled).map((b) {
      final cat = categoryById(b.categoryId);
      return BudgetUsage(
        budget: b,
        categoryName: cat?.name ?? 'Deleted category',
        spent: Ledger.spentIn(
          scopeTxns(b.scope),
          b.categoryId,
          from: range.start,
          to: range.end,
          scope: b.scope,
          categories: categories,
        ),
      );
    }).toList()..sort((a, b) => b.ratio.compareTo(a.ratio));
  }

  Future<void> addBudget(Budget b) async {
    budgets = [...budgets, b];
    await store.putBudget(b);
    notifyListeners();
  }

  Future<void> updateBudget(Budget b) async {
    budgets = budgets.map((e) => e.id == b.id ? b : e).toList();
    await store.putBudget(b);
    notifyListeners();
  }

  Future<void> deleteBudget(String id) async {
    budgets = budgets.where((e) => e.id != id).toList();
    await store.deleteBudget(id);
    notifyListeners();
  }

  Future<void> addRecurring(RecurringRule r) async {
    recurringRules = [...recurringRules, r];
    await store.putRecurring(r);
    notifyListeners();
  }

  Future<void> updateRecurring(RecurringRule r) async {
    recurringRules = recurringRules.map((e) => e.id == r.id ? r : e).toList();
    await store.putRecurring(r);
    notifyListeners();
  }

  Future<void> deleteRecurring(String id) async {
    recurringRules = recurringRules.where((e) => e.id != id).toList();
    await store.deleteRecurring(id);
    notifyListeners();
  }

  /// Automatically post recurring transactions that are due.
  /// Returns the number of transactions created.
  Future<int> postDueRecurring({DateTime? now}) async {
    final today = now ?? DateTime.now();
    var created = 0;
    for (final snapshot in List<RecurringRule>.from(recurringRules)) {
      // Re-read the rule from the store: an edit saved while an earlier
      // rule was being posted must not be reverted by writing back a
      // stale copy with only lastPosted changed.
      final raw = store.recurring.get(snapshot.id);
      if (raw is! Map) continue;
      final r = RecurringRule.fromMap(Map<String, dynamic>.from(raw));
      // A rule in a currency that is no longer defined is not posted at
      // a made-up rate; it waits until the currency exists again.
      if (!settings.hasCurrency(r.currency)) continue;
      final dues = r.pendingDues(today);
      if (dues.isEmpty) continue;
      for (final d in dues) {
        // Deterministic occurrence IDs make posting idempotent if the app closes
        // after writing a transaction but before advancing lastPosted.
        final occurrenceId = 'rec:${r.id}:${d.millisecondsSinceEpoch}';
        if (store.transactions.containsKey(occurrenceId)) continue;
        await store.putTxn(
          Txn(
            id: occurrenceId,
            kind: r.kind,
            amount: r.amount,
            currency: r.currency,
            rateToBase: _rateOf(r.currency),
            date: d,
            categoryId: r.categoryId,
            customerId: r.customerId,
            note: r.note.isEmpty ? r.title : r.note,
            scope: r.scope,
            createdAt: DateTime.now(),
          ),
        );
        created++;
      }
      final latestRaw = store.recurring.get(r.id);
      final latest = latestRaw is Map
          ? RecurringRule.fromMap(Map<String, dynamic>.from(latestRaw))
          : r;
      final updated = latest.copyWith(lastPosted: dues.last);
      await store.putRecurring(updated);
      recurringRules = recurringRules
          .map((e) => e.id == updated.id ? updated : e)
          .toList();
    }
    if (created > 0) {
      transactions = store.loadTxns()..sort((a, b) => b.date.compareTo(a.date));
      notifyListeners();
    }
    return created;
  }

  /// Record a quick expense or income from a dashboard button.
  Future<Txn> addQuickExpense(
    QuickExpense q, {
    double? amount,
    DateTime? date,
  }) {
    return addTxn(
      Txn(
        id: LocalStore.newId(),
        kind: q.kind,
        amount: amount ?? q.amount,
        // Quick amounts are entered in the base currency; hardcoding IRT
        // mispriced them whenever the base currency was changed.
        currency: settings.baseCurrency,
        rateToBase: settings.base.rateToBase,
        date: date ?? DateTime.now(),
        categoryId: q.categoryId,
        note: q.label,
        scope: q.scope,
        createdAt: DateTime.now(),
      ),
    );
  }

  Future<void> addQuickButton(QuickExpense q) async {
    quickExpenses = [...quickExpenses, q]
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    await store.putQuickExpense(q);
    notifyListeners();
  }

  Future<void> updateQuickButton(QuickExpense q) async {
    quickExpenses = (quickExpenses.map((e) => e.id == q.id ? q : e).toList())
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    await store.putQuickExpense(q);
    notifyListeners();
  }

  Future<void> deleteQuickButton(String id) async {
    quickExpenses = quickExpenses.where((e) => e.id != id).toList();
    await store.deleteQuickExpense(id);
    notifyListeners();
  }

  /// Quickly record a receipt from or payment to a customer.
  Future<Txn> addPayment({
    required Customer customer,
    required double amount,
    required String currencyCode,
    required DateTime date,
    bool isReceive = true,
    String note = '',
    String? categoryId,
  }) => addTxn(
    Txn(
      id: LocalStore.newId(),
      kind: isReceive
          ? TxnKind.receive
          : (balanceOf(customer) < -0.5
                ? TxnKind.payablePayment
                : TxnKind.refund),
      amount: amount,
      currency: currencyCode,
      rateToBase: _rateOf(currencyCode),
      date: date,
      // A refund is contra-revenue, not an expense category; a payable
      // settlement keeps the expense category it settles.
      categoryId: (!isReceive && balanceOf(customer) >= -0.5)
          ? null
          : categoryId ?? (isReceive ? defaultIncomeCategoryId : null),
      customerId: customer.id,
      note: note.isEmpty
          ? (isReceive
                ? 'Payment received'
                : (balanceOf(customer) < -0.5
                      ? 'Payable settlement'
                      : 'Refund to customer'))
          : note,
      createdAt: DateTime.now(),
    ),
  );

  // ---------------- Categories ----------------
  static int _compareCategories(Category a, Category b) {
    final k = a.kind.index.compareTo(b.kind.index);
    return k != 0 ? k : a.sortOrder.compareTo(b.sortOrder);
  }

  Future<Category> addCategory(
    String name,
    TxnKind kind, {
    TxnScope scope = TxnScope.business,
    String? parentId,
    bool isShortcut = false,
  }) async {
    final list = categoriesOf(kind, scope: scope);
    final parent = _validParent(parentId, kind, scope);
    final created = Category(
      id: LocalStore.newId(),
      name: name.trim(),
      kind: kind,
      sortOrder: list.isEmpty ? 0 : list.last.sortOrder + 1,
      scope: scope,
      parentId: parent?.id,
      isShortcut: isShortcut,
    );
    await store.putCategory(created);
    categories = [...categories, created]..sort(_compareCategories);
    notifyListeners();
    return created;
  }

  /// Toggles (or explicitly sets) whether category [id] is pinned as a
  /// 1-tap shortcut on the transaction recording sheet.
  Future<void> toggleCategoryShortcut(String id, [bool? value]) async {
    final c = categoryById(id);
    if (c == null) return;
    final updated = c.copyWith(isShortcut: value ?? !c.isShortcut);
    await store.putCategory(updated);
    categories = categories.map((e) => e.id == id ? updated : e).toList();
    notifyListeners();
  }

  /// A parent must exist, share the child's kind and scope, and be
  /// top-level itself (the nesting is exactly one level deep).
  Category? _validParent(String? parentId, TxnKind kind, TxnScope scope) {
    final parent = categoryById(parentId);
    if (parent == null || parent.parentId != null) return null;
    if (parent.kind != kind || parent.scope != scope) return null;
    return parent;
  }

  /// Moves [id] under [parentId] (or to the top level with null). Keeping
  /// the nesting one level deep: any children of [id] are flattened back
  /// to the top level when it becomes a child itself.
  Future<void> setCategoryParent(String id, String? parentId) async {
    final c = categoryById(id);
    if (c == null) return;
    if (parentId == c.parentId) return;
    final parent = _validParent(parentId, c.kind, c.scope);
    if (parent == null && parentId != null) return;
    await store.putCategory(
      c.copyWith(parentId: parent?.id, clearParentId: parent == null),
    );
    final flattened = <String, String?>{};
    for (final child in categories) {
      if (child.parentId == id) flattened[child.id] = null;
    }
    for (final entry in flattened.entries) {
      final child = categoryById(entry.key)!;
      await store.putCategory(
        child.copyWith(
          parentId: entry.value,
          clearParentId: entry.value == null,
        ),
      );
    }
    await reload();
  }

  /// The picker order for a kind and scope: parents ranked by group usage
  /// (their own transactions plus the transactions of their children),
  /// each child directly under its parent, the rest following creation
  /// order. A frequently used child keeps its parent near the top too.
  List<Category> pickOrderCategories(
    TxnKind kind, {
    TxnScope scope = TxnScope.business,
  }) {
    final all = categoriesOf(kind, scope: scope);
    final counts = <String, int>{};
    for (final t in transactions) {
      final id = t.categoryId;
      if (id == null || t.scope != scope) continue;
      final ck = t.kind == TxnKind.income || t.kind == TxnKind.receive
          ? TxnKind.income
          : TxnKind.expense;
      if (ck != kind) continue;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final byId = {for (final c in all) c.id: c};
    final childrenOf = <String, List<Category>>{};
    final tops = <Category>[];
    for (final c in all) {
      final parent = c.parentId == null ? null : byId[c.parentId];
      if (parent == null) {
        tops.add(c);
      } else {
        (childrenOf[parent.id] ??= []).add(c);
      }
    }
    int weight(Category c) =>
        (counts[c.id] ?? 0) +
        (childrenOf[c.id] ?? const <Category>[]).fold<int>(
          0,
          (s, k) => s + (counts[k.id] ?? 0),
        );
    for (final kids in childrenOf.values) {
      kids.sort((a, b) {
        final d = (counts[b.id] ?? 0).compareTo(counts[a.id] ?? 0);
        return d != 0 ? d : a.sortOrder.compareTo(b.sortOrder);
      });
    }
    tops.sort((a, b) {
      final d = weight(b).compareTo(weight(a));
      return d != 0 ? d : a.sortOrder.compareTo(b.sortOrder);
    });
    final out = <Category>[];
    for (final p in tops) {
      out.add(p);
      out.addAll(childrenOf[p.id] ?? const <Category>[]);
    }
    return out;
  }

  Future<void> renameCategory(Category c, String newName) async {
    final updated = c.copyWith(name: newName.trim());
    await store.putCategory(updated);
    categories = categories.map((e) => e.id == c.id ? updated : e).toList();
    notifyListeners();
  }

  /// Atomically updates name, parent, and shortcut pin for [c] in a single
  /// store transaction + reload.
  Future<void> updateCategoryDetails(
    Category c, {
    required String name,
    String? parentId,
    bool? isShortcut,
  }) async {
    final parent = _validParent(parentId, c.kind, c.scope);
    if (parent == null && parentId != null) return;
    await store.putCategory(
      c.copyWith(
        name: name.trim(),
        parentId: parent?.id,
        clearParentId: parent == null,
        isShortcut: isShortcut ?? c.isShortcut,
      ),
    );
    if (parent != null) {
      for (final child
          in categories.where((k) => k.parentId == c.id).toList()) {
        await store.putCategory(child.copyWith(clearParentId: true));
      }
    }
    await reload();
  }

  Future<void> deleteCategory(String id) async {
    for (final t in transactions.where((t) => t.categoryId == id).toList()) {
      await store.putTxn(t.copyWith(clearCategory: true));
    }
    // Orphan any children: they keep their data and move to the top level
    // instead of keeping a dangling parent reference.
    for (final child in categories.where((c) => c.parentId == id).toList()) {
      await store.putCategory(child.copyWith(clearParentId: true));
    }
    // Nothing may keep pointing at the deleted category, or the next
    // backup carries a dangling reference: a budget on it has nothing
    // left to measure and goes; recurring rules and quick buttons keep
    // working, uncategorized.
    for (final b in budgets.where((b) => b.categoryId == id).toList()) {
      await store.deleteBudget(b.id);
    }
    for (final r in recurringRules.where((r) => r.categoryId == id).toList()) {
      await store.putRecurring(r.copyWith(clearCategory: true));
    }
    for (final q in quickExpenses.where((q) => q.categoryId == id).toList()) {
      await store.putQuickExpense(q.copyWith(clearCategory: true));
    }
    await store.deleteCategory(id);
    await reload();
  }

  // ---------------- Plans ----------------
  Future<Plan> addPlan(Plan p) async {
    final created = Plan(
      id: LocalStore.newId(),
      name: p.name,
      price: p.price,
      currency: p.currency,
      durationValue: p.durationValue,
      durationUnit: p.durationUnit,
      note: p.note,
      dataLimitGb: p.dataLimitGb,
    );
    await store.putPlan(created);
    plans = [...plans, created]..sort((a, b) => a.name.compareTo(b.name));
    notifyListeners();
    return created;
  }

  Future<void> updatePlan(Plan p) async {
    await store.putPlan(p);
    final idx = plans.indexWhere((e) => e.id == p.id);
    if (idx >= 0) {
      plans = [...plans]
        ..[idx] = p
        ..sort((a, b) => a.name.compareTo(b.name));
    } else {
      plans = [...plans, p]..sort((a, b) => a.name.compareTo(b.name));
    }
    notifyListeners();
  }

  Future<void> deletePlan(String id) async {
    final plan = planById(id);
    final isInUse = subscriptions.any((s) => s.planId == id);
    if (plan != null && isInUse) {
      // Keep the plan available to existing subscriptions (renewal pricing and
      // duration still depend on it), while hiding it from new sales.
      await store.putPlan(plan.copyWith(archived: true));
    } else {
      await store.deletePlan(id);
    }
    await reload();
  }

  // ---------------- Settings ----------------
  Future<void> updateSettings(AppSettings s) async {
    final reminderChanged =
        s.dailyReminder != settings.dailyReminder ||
        s.reminderHour != settings.reminderHour ||
        s.reminderMinute != settings.reminderMinute ||
        s.notificationSoundUri != settings.notificationSoundUri ||
        // The reminder text is baked into the scheduled notification, so a
        // language switch must reschedule it in the new language.
        s.languageCode != settings.languageCode;
    final wasEnabled = settings.dailyReminder;
    settings = s;
    _syncGlobals();
    await store.saveSettings(s);
    notifyListeners();
    if (!reminderChanged) return;
    if (s.dailyReminder) {
      await scheduleDailyReminder();
    } else if (wasEnabled) {
      await cancelDailyReminder();
    }
  }

  /// Schedule the daily reminder only when the user has enabled it.
  /// When the reminder is off, avoid initializing the notification plugin so
  /// app startup stays lightweight and dependency-free.
  Future<void> scheduleDailyReminder() async {
    if (!reminder.supported || !settings.dailyReminder) return;
    try {
      await reminder.scheduleDaily(
        hour: settings.reminderHour,
        minute: settings.reminderMinute,
        // Baked into the scheduled notification: translate with the saved
        // settings language explicitly — the global language code only
        // catches up when MaterialApp rebuilds, which can be later.
        title: AppLocalization.text(
          'Expense reminder',
          languageCode: settings.languageCode,
        ),
        body: AppLocalization.text(
          'Have you recorded today’s expenses and income?',
          languageCode: settings.languageCode,
        ),
        soundUri: settings.notificationSoundUri,
        soundName: settings.notificationSoundName,
      );
    } catch (_) {
      // The app must keep working if notifications are unavailable.
    }
  }

  /// Cancel the scheduled reminder.
  Future<void> cancelDailyReminder() async {
    if (!reminder.supported) return;
    try {
      await reminder.cancelDaily();
    } catch (_) {
      // Ignore possible plugin errors.
    }
  }

  /// Visible transactions after applying the scope filter.
  List<Txn> get visibleTxns {
    _syncCache();
    return _visibleTxns ??= scopeFilter == null
        ? transactions
        : transactions.where((t) => t.scope == scopeFilter).toList();
  }

  Future<void> upsertCurrency(CurrencyDef def) async {
    if (def.code.trim().isEmpty ||
        !def.rateToBase.isFinite ||
        def.rateToBase <= 0) {
      throw ArgumentError.value(
        def.rateToBase,
        'rateToBase',
        'A currency rate must be positive',
      );
    }
    // The base currency's rate is definitionally 1; letting it drift
    // would silently rescale every converted report.
    final effective = def.code == settings.baseCurrency
        ? def.copyWith(rateToBase: 1)
        : def;
    final list = [...settings.currencies];
    final i = list.indexWhere((c) => c.code == effective.code);
    if (i >= 0) {
      list[i] = effective;
    } else {
      list.add(effective);
    }
    await updateSettings(settings.copyWith(currencies: list));
  }

  /// Whether any record still denominates money in [code]. Deleting
  /// such a currency would leave those records pointing at a definition
  /// that no longer exists: symbol/decimals fall back to Toman and
  /// future edits re-rate them at 1, quietly corrupting amounts.
  ///
  /// Currencies a bank SMS can be parsed into ([smsCurrencies]) also
  /// count as in use: approving such an SMS after the currency was
  /// removed would otherwise book foreign money at a made-up rate.
  bool currencyInUse(String code) =>
      code == settings.baseCurrency ||
      smsCurrencies.contains(code) ||
      currencyUsedByRecords(code);

  /// Whether a stored record denominates money in [code] (the part of
  /// [currencyInUse] the user can see in their data, as opposed to the
  /// base/SMS locks — the UI words the refusal differently for each).
  bool currencyUsedByRecords(String code) =>
      transactions.any((t) => t.currency == code) ||
      subscriptions.any((s) => s.currency == code) ||
      plans.any((p) => p.currency == code) ||
      recurringRules.any((r) => r.currency == code);

  /// Currency codes the SMS parser can produce besides Toman/Rial.
  static const Set<String> smsCurrencies = {'USD', 'EUR'};

  /// Remove a currency definition. Returns false — and changes
  /// nothing — for the base currency or one still in use; the caller
  /// tells the user why instead of the ledger silently losing the
  /// definition under existing records.
  Future<bool> removeCurrency(String code) async {
    if (currencyInUse(code)) return false;
    final list = settings.currencies.where((c) => c.code != code).toList();
    if (list.length == settings.currencies.length) return false;
    await updateSettings(settings.copyWith(currencies: list));
    return true;
  }

  // ---------------- App lock ----------------
  /// Is the PIN lock turned on?
  bool get hasAppLock => (settings.pinHash ?? '').isNotEmpty;

  /// Check a PIN against the stored hash. Always false when there is no lock,
  /// so callers cannot accidentally "unlock" an unprotected app with junk.
  ///
  /// Pure check with no side effects — UI entry points must use
  /// [attemptPin] instead, or the attempt throttle can be bypassed by
  /// guessing through whichever screen forgot to count.
  bool verifyPin(String pin) =>
      hasAppLock && AppLock.verify(pin, settings.pinHash);

  // In-memory mirror of the persisted throttle state (loaded in
  // _loadFrom). Attempts update this synchronously and persist
  // fire-and-forget: awaiting Hive file IO before answering would
  // stall the lock screen (and deadlock widget tests in fake async),
  // while the write itself is queued to disk immediately. The worst
  // case of killing the app in the same instant is one unrecorded
  // failure, since every earlier failure was already persisted.
  int _pinFailures = 0;

  /// Wall-clock end of the lockout: display and legacy fallback only.
  DateTime? _pinLockedUntil;

  /// Length of the current lockout, in milliseconds.
  int? _pinLockMs;

  /// Device time-since-boot when the lockout began (Android), so moving
  /// the date/time forward cannot shorten it, even across restarts.
  int? _pinLockElapsedStart;

  /// Wall time of the last wrong PIN: a wall clock earlier than this means
  /// the clock was moved backwards. That is handled once, at load, by
  /// serving the lockout a single time and re-anchoring the wall-clock
  /// fields (see [_loadPinAttemptState]); it must never re-arm the
  /// lockout on every attempt, or a clock set far back would lock the
  /// owner out until the wall clock caught up.
  DateTime? _pinLastFailureAt;

  /// In-process monotonic clock; the lockout start on it for this session.
  final Stopwatch _procClock = Stopwatch()..start();
  int? _lockProcStart;

  /// Device elapsed-realtime minus [_procClock] once known.
  int? _deviceClockOffset;

  int? get _deviceNowMs {
    final offset = _deviceClockOffset;
    return offset == null ? null : offset + _procClock.elapsedMilliseconds;
  }

  /// In-memory mirror of the persisted record-sales consumed ids
  /// (loaded in _loadFrom, capped in LocalStore).
  Set<String> _recordSalesConsumedIds = {};

  void _loadPinAttemptState(LocalStore s) {
    final state = s.pinAttemptState();
    _pinFailures = state.failures;
    _pinLockedUntil = state.lockedUntil;
    _pinLockMs = state.lockMs;
    _pinLockElapsedStart = state.lockElapsedStart;
    _pinLastFailureAt = state.lastFailureAt;
    _lockProcStart = null;
    final now = DateTime.now();
    final until = _pinLockedUntil;
    var lockMs = _pinLockMs;
    if ((lockMs == null || lockMs <= 0) &&
        until != null &&
        until.isAfter(now)) {
      // Legacy state (only a wall-clock deadline was stored): convert
      // it to a bounded lockout. A deadline further out than the
      // longest lockout means the clock was moved back after it was
      // set; serving the raw wall difference would lock the owner out
      // until the clock caught up.
      lockMs = until
          .difference(now)
          .inMilliseconds
          .clamp(0, AppLock.maxLockout.inMilliseconds);
      _pinLockMs = lockMs;
    }
    if (lockMs != null && lockMs > AppLock.maxLockout.inMilliseconds) {
      // No legitimate lockout is longer than the cap; clamp corrupt
      // or clock-shifted state to one maximum lockout.
      lockMs = AppLock.maxLockout.inMilliseconds;
      _pinLockMs = lockMs;
    }
    if (lockMs != null && lockMs > 0) {
      final last = _pinLastFailureAt;
      final clockMovedBack =
          (last != null && now.isBefore(last)) ||
          (until != null &&
              until.isAfter(now.add(Duration(milliseconds: lockMs))));
      if (clockMovedBack) {
        // The wall clock was moved back since the last wrong PIN:
        // serve the whole lockout once rather than trust either
        // reading, and re-anchor the wall-clock fields to now (and
        // persist them) so neither a later attempt nor an app restart
        // re-arms it. The device elapsed-realtime anchor is kept:
        // where that clock exists it stays the authority and may
        // show the lockout already served in real time.
        _lockProcStart = _procClock.elapsedMilliseconds;
        _pinLastFailureAt = now;
        _pinLockedUntil = now.add(Duration(milliseconds: lockMs));
        _persistPinAttempts();
      } else {
        final wallRemaining = until == null
            ? 0
            : until.difference(now).inMilliseconds.clamp(0, lockMs);
        if (wallRemaining > 0) {
          _lockProcStart =
              _procClock.elapsedMilliseconds - (lockMs - wallRemaining);
        }
        if (state.lockMs != lockMs) {
          // Persist the legacy conversion / clamp so the bounded
          // form is what the next load sees.
          _persistPinAttempts();
        }
      }
    }
    unawaited(refreshPinClock());
  }

  /// Learn (or refresh) the device's monotonic clock (Android) and
  /// reconcile a pending lockout with it: a lockout that began before a
  /// reboot starts over, and one that the wall clock "expired" early is
  /// restored. Refreshed by the lock screen's countdown, because the
  /// in-process clock it extrapolates from pauses while the phone sleeps.
  Future<void> refreshPinClock() async {
    final device = await MonotonicClock.deviceElapsedMs();
    if (device == null) return;
    final before = pinLockedUntil != null;
    final proc = _procClock.elapsedMilliseconds;
    _deviceClockOffset = device - proc;
    final lockMs = _pinLockMs;
    if (lockMs != null && lockMs > 0) {
      final start = _pinLockElapsedStart;
      if (start == null) {
        final procStart = _lockProcStart;
        if (procStart != null) {
          _pinLockElapsedStart = _deviceClockOffset! + procStart;
          _persistPinAttempts();
        }
      } else if (device < start) {
        // Rebooted since the lockout began: serve it again in full.
        _pinLockElapsedStart = device;
        _lockProcStart = proc;
        _pinLockedUntil = DateTime.now().add(Duration(milliseconds: lockMs));
        _persistPinAttempts();
      }
    }
    if ((pinLockedUntil != null) != before) notifyListeners();
  }

  /// Lockout time still to serve, judged by the monotonic clocks where
  /// available and by the wall clock only as a fallback.
  Duration _pinLockRemainingNow() {
    final lockMs = _pinLockMs;
    final now = DateTime.now();
    if (lockMs == null || lockMs <= 0) {
      // Legacy state (only a wall-clock deadline was stored); load
      // converts it to a bounded lockout, and the clamp keeps even
      // an unconverted deadline within one maximum lockout.
      final until = _pinLockedUntil;
      if (until == null || !until.isAfter(now)) return Duration.zero;
      final remaining = until.difference(now);
      return remaining > AppLock.maxLockout
          ? AppLock.maxLockout
          : remaining;
    }
    int remaining;
    final device = _deviceNowMs;
    final deviceStart = _pinLockElapsedStart;
    final procStart = _lockProcStart;
    if (device != null && deviceStart != null) {
      remaining = device < deviceStart
          ? lockMs
          : lockMs - (device - deviceStart);
    } else if (procStart != null) {
      remaining = lockMs - (_procClock.elapsedMilliseconds - procStart);
    } else {
      final last = _pinLastFailureAt;
      final until = _pinLockedUntil;
      if (last != null && now.isBefore(last)) {
        // Clock moved back and no monotonic anchor yet (load normally
        // anchors this): anchor once, here, so the lockout counts
        // down from this observation instead of reporting the full
        // lockout forever.
        _lockProcStart ??= _procClock.elapsedMilliseconds;
        remaining =
            lockMs - (_procClock.elapsedMilliseconds - _lockProcStart!);
      } else {
        remaining = until == null ? 0 : until.difference(now).inMilliseconds;
      }
    }
    if (remaining <= 0) return Duration.zero;
    return Duration(milliseconds: remaining.clamp(0, lockMs));
  }

  /// When PIN entry unlocks again after too many wrong attempts, or
  /// null when entry is currently allowed.
  DateTime? get pinLockedUntil {
    final remaining = _pinLockRemainingNow();
    if (remaining <= Duration.zero) return null;
    return DateTime.now().add(remaining);
  }

  Future<void> _pinPersistFuture = Future<void>.value();

  void _persistPinAttempts() {
    // Initiate the write in the root zone: the throttle state must
    // reach disk even if the calling zone goes away (and, in widget
    // tests, a Hive write started in fake async would otherwise never
    // complete and would wedge store.close() in tearDown).
    _pinPersistFuture = Zone.root.run(
      () => store
          .savePinAttemptState(
            failures: _pinFailures,
            lockedUntil: _pinLockedUntil,
            lockMs: _pinLockMs,
            lockElapsedStart: _pinLockElapsedStart,
            lastFailureAt: _pinLastFailureAt,
          )
          .catchError((_) {}),
    );
    unawaited(_pinPersistFuture);
  }

  /// Wait for the latest throttle state to reach disk. Attempts do not
  /// await this (the lock screen must answer immediately); it exists
  /// for tests and for lifecycle points that can afford to flush.
  Future<void> flushPinAttempts() => _pinPersistFuture;

  /// Remaining lockout, rounded up to whole seconds for display.
  Duration get pinLockRemaining => _pinLockRemainingNow();

  void _resetPinThrottleInMemory() {
    _pinFailures = 0;
    _pinLockedUntil = null;
    _pinLockMs = null;
    _pinLockElapsedStart = null;
    _pinLastFailureAt = null;
    _lockProcStart = null;
  }

  bool get _pinThrottleClear =>
      _pinFailures == 0 &&
      _pinLockedUntil == null &&
      _pinLockMs == null &&
      _pinLastFailureAt == null;

  /// One PIN entry attempt, throttled per [AppLock.lockoutFor].
  ///
  /// The failure count lives on disk (device-local, outside backups),
  /// so killing/restarting the app or restoring a backup does not
  /// reset it. A correct PIN clears the count; attempts made during a
  /// lockout are refused without checking the PIN at all, so the
  /// lockout cannot be used as an oracle for the right guess. The
  /// lockout runs on a monotonic clock, so changing the phone's date or
  /// time does not end it.
  Future<PinAttemptResult> attemptPin(String pin) async {
    if (!hasAppLock) return PinAttemptResult.wrong;
    if (_pinLockMs != null) await refreshPinClock();
    if (pinLockedUntil != null) return PinAttemptResult.lockedOut;
    final now = DateTime.now();
    // A wall clock earlier than the last failure does NOT re-arm the
    // lockout here. The monotonic lockout above has been served, so
    // the PIN is checked: re-arming on every attempt would refuse
    // even the correct PIN until the wall clock caught up with the
    // last failure, however far back it was set. Brute-force
    // protection is unchanged — a wrong PIN below still increments
    // the persisted failure count and starts the next lockout.
    if (verifyPin(pin)) {
      // Skip the disk write when there is nothing to clear: the common
      // unlock path stays free of Hive IO entirely.
      if (!_pinThrottleClear) {
        _resetPinThrottleInMemory();
        _persistPinAttempts();
      }
      _upgradePinHashIfNeeded(pin);
      return PinAttemptResult.success;
    }
    _pinFailures += 1;
    _pinLastFailureAt = now;
    final lockout = AppLock.lockoutFor(_pinFailures);
    if (lockout == Duration.zero) {
      _pinLockedUntil = null;
      _pinLockMs = null;
      _pinLockElapsedStart = null;
      _lockProcStart = null;
    } else {
      _startPinLockout(lockout, now);
    }
    _persistPinAttempts();
    notifyListeners();
    return lockout == Duration.zero
        ? PinAttemptResult.wrong
        : PinAttemptResult.lockedOut;
  }

  void _startPinLockout(Duration lockout, DateTime now) {
    _pinLockMs = lockout.inMilliseconds;
    _pinLockedUntil = now.add(lockout);
    _lockProcStart = _procClock.elapsedMilliseconds;
    _pinLockElapsedStart = _deviceNowMs;
  }

  /// Replace a legacy (single SHA-256) PIN hash with the current PBKDF2
  /// one, using the PIN the user just entered correctly. Fire-and-forget
  /// like the throttle write, so unlocking never waits on disk.
  void _upgradePinHashIfNeeded(String pin) {
    if (!AppLock.needsRehash(settings.pinHash)) return;
    final upgraded = AppLock.hash(pin);
    unawaited(
      Zone.root.run(
        () => updateSettings(
          settings.copyWith(pinHash: upgraded),
        ).catchError((_) {}),
      ),
    );
  }

  /// Clear the wrong-PIN count after a successful biometric unlock:
  /// the owner proved themselves, so the throttle has done its job.
  Future<void> clearPinAttempts() async {
    if (_pinThrottleClear) return;
    _resetPinThrottleInMemory();
    _persistPinAttempts();
  }

  /// Turn the lock on, or change an existing PIN. A new PIN must not be
  /// one of the first guesses anyone would try ([AppLock.isTrivialPin]).
  Future<void> setPin(String pin) async {
    if (!AppLock.isValidPin(pin)) {
      throw ArgumentError.value(pin, 'pin', 'A PIN must be 4-8 digits');
    }
    if (AppLock.isTrivialPin(pin)) {
      throw ArgumentError.value(pin, 'pin', 'This PIN is too easy to guess');
    }
    await updateSettings(settings.copyWith(pinHash: AppLock.hash(pin)));
    _resetPinThrottleInMemory();
    await store.savePinAttemptState(failures: 0);
  }

  /// Turn the lock off. This also drops biometric unlock, which only ever
  /// existed as a shortcut past the PIN.
  Future<void> clearPin() async {
    await updateSettings(settings.copyWith(clearPin: true));
    _resetPinThrottleInMemory();
    await store.savePinAttemptState(failures: 0);
  }

  /// Is fingerprint/face unlock switched on?
  ///
  /// Always false without a PIN: biometrics are a shortcut past the PIN, not
  /// a lock of their own, so there would be nothing to unlock.
  bool get biometricUnlock => hasAppLock && settings.biometricUnlock;

  /// Turning it on without a PIN is ignored rather than stored, so the flag
  /// on disk can never disagree with [biometricUnlock].
  Future<void> setBiometricUnlock(bool enabled) =>
      updateSettings(settings.copyWith(biometricUnlock: enabled && hasAppLock));

  // ---------------- Bank SMS ----------------
  /// Number of suggestions awaiting approval.
  int get smsPendingCount => smsSuggestions.length;

  /// Built-in bank rules with any user edits applied.
  List<BankRule> get effectiveBuiltinRules {
    final overrides = {for (final r in smsRules) r.id: r};
    return [
      for (final b in builtinBankRules)
        if (overrides.containsKey(b.id))
          overrides[b.id]!.copyWith(custom: false)
        else
          b,
    ];
  }

  /// User-created rules (excluding edits to built-in rules).
  List<BankRule> get customSmsRules {
    final builtinIds = {for (final b in builtinBankRules) b.id};
    return smsRules.where((r) => !builtinIds.contains(r.id)).toList();
  }

  /// Whether a built-in bank rule has user-saved customizations.
  bool isBuiltinSmsRuleModified(String ruleId) {
    final builtinIds = {for (final b in builtinBankRules) b.id};
    return builtinIds.contains(ruleId) && smsRules.any((r) => r.id == ruleId);
  }

  /// The bank rules that are in effect right now: custom rules first (like
  /// [SmsParser.findRule] prefers them), the built-in ones after, minus the
  /// ones the user turned off.
  List<BankRule> get activeSmsRules => [
    ...customSmsRules,
    ...effectiveBuiltinRules,
  ].where((rule) => isSmsRuleEnabled(rule.id)).toList();

  /// Built-in rules are enabled unless explicitly disabled in settings.
  bool isSmsRuleEnabled(String ruleId) =>
      !settings.disabledSmsRuleIds.contains(ruleId);

  /// Persist a per-rule switch and immediately apply it to the review queue.
  Future<void> setSmsRuleEnabled(String ruleId, bool enabled) async {
    final disabledRuleIds = settings.disabledSmsRuleIds.toSet();
    final wasEnabled = !disabledRuleIds.contains(ruleId);
    if (wasEnabled == enabled) return;

    if (enabled) {
      disabledRuleIds.remove(ruleId);
    } else {
      disabledRuleIds.add(ruleId);
    }
    final sortedIds = disabledRuleIds.toList()..sort();
    await updateSettings(settings.copyWith(disabledSmsRuleIds: sortedIds));
    await _refreshPendingSms();
  }

  Future<void> _refreshPendingSms() async {
    final disabledRuleIds = settings.disabledSmsRuleIds.toSet();
    final refreshed =
        smsSuggestions
            .map((sms) {
              final parsed = SmsParser.parse(
                sms.message,
                extraRules: smsRules,
                disabledRuleIds: disabledRuleIds,
              );
              // A pasted message the user already queued must survive a rule
              // toggle even when no bank matched it, and a duplicate the
              // user restored stays restored.
              return parsed.copyWith(
                manual: sms.manual,
                restored: sms.restored,
              );
            })
            .where((sms) => sms.isTransaction || sms.manual)
            .toList()
          ..sort((a, b) => b.message.date.compareTo(a.message.date));
    smsSuggestions = collapseTwins(refreshed);
    // Collapsed twins must be marked reviewed, not just dropped from the
    // queue, or the next inbox sync resurrects them.
    final keptKeys = {for (final s in smsSuggestions) s.key};
    await _rejectTwins(refreshed.where((s) => !keptKeys.contains(s.key)));
    notifyListeners();
  }

  /// Queues a bank message the user pasted into the review page.
  ///
  /// Pasted messages remain available when the user declines inbox access.
  /// A message that matches no active bank rule is still accepted when it
  /// clearly contains an amount and a direction, so a paste from a bank the
  /// rule list does not cover is not thrown away.
  ///
  /// Duplicates are matched on the message body as well as the sender/time
  /// twin window, because a pasted message has no sender and may be pasted
  /// again after the window (or after a restart).
  SmsImportResult importSmsText(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return SmsImportResult.notRecognized;

    final message = SmsMessage(
      id: 'pasted-${DateTime.now().microsecondsSinceEpoch}',
      address: '',
      body: text,
      date: DateTime.now(),
    );
    final parsed = SmsParser.parse(
      message,
      extraRules: smsRules,
      disabledRuleIds: settings.disabledSmsRuleIds.toSet(),
    );
    if (!parsed.isTransaction && !parsed.isPotentialUnrecognizedTransaction) {
      return SmsImportResult.notRecognized;
    }
    // Potential-but-unmatched messages are still queued: the review sheet
    // shows "Unknown bank" and the user confirms every field. They carry the
    // `manual` mark so `approveSms` accepts them without weakening the rule
    // check for inbox messages.
    final queued = parsed.isTransaction ? parsed : parsed.asManual();

    final normalized = SmsParser.normalize(text).trim();
    final alreadyQueued = smsSuggestions.any(
      (s) => SmsParser.normalize(s.message.body).trim() == normalized,
    );
    final alreadyReviewed = smsHistory.any(
      (h) => SmsParser.normalize(h.message.body).trim() == normalized,
    );
    if (alreadyQueued ||
        alreadyReviewed ||
        smsSuggestions.any(isTwinSmsOf(queued)) ||
        _isTwinOfHistory(queued)) {
      return SmsImportResult.duplicate;
    }

    smsSuggestions = [queued, ...smsSuggestions]
      ..sort((a, b) => b.message.date.compareTo(a.message.date));
    notifyListeners();
    return SmsImportResult.added;
  }

  /// Adds recognized messages from a permission-gated Android inbox read or
  /// an explicitly enabled incoming-SMS notification.
  ///
  /// Unlike pasted text, received inbox messages must match an enabled bank
  /// rule.
  /// Unknown senders, OTPs, and other non-transaction messages are ignored.
  /// A message whose exact key is already queued or reviewed is not
  /// resurrected. A message that merely *looks* like a repeat — identical
  /// sender and text within [sameSmsWindow], or a twin of a queued or
  /// reviewed message — is never silently dropped: identical text is
  /// also what a second, real deposit of the same amount looks like
  /// when the bank sends no balance or reference. Such messages are
  /// set aside with [SmsHistoryEntry.duplicateStatus], listed with the
  /// rejected messages, and restorable to the queue by the user.
  int importInboxSms(Iterable<SmsMessage> messages) {
    final seenKeys = <String>{};
    final currentStore = _store;
    if (currentStore != null) {
      // Keep status-only entries from older app versions from being queued
      // again even though those records have no displayable SMS body.
      seenKeys.addAll(currentStore.loadSmsState().keys);
    }
    seenKeys
      ..addAll(smsSuggestions.map((sms) => sms.key))
      ..addAll(smsHistory.map((entry) => entry.key));
    final manualBodies = <String>{
      ...smsSuggestions
          .where((sms) => sms.message.address.isEmpty)
          .map((sms) => SmsParser.normalize(sms.message.body).trim()),
      ...smsHistory
          .where(
            (entry) => entry.message.address.isEmpty && !entry.wasDuplicate,
          )
          .map((entry) => SmsParser.normalize(entry.message.body).trim()),
    };
    // The same SMS seen by the arrival receiver and by an inbox sync can
    // carry different timestamps (network/SMSC time vs. device receive
    // time), so its time-based key differs. Match it on sender + text
    // within a day instead. Messages the app itself set aside as
    // duplicates do not count as "seen" here: otherwise a daily
    // identical deposit would chain — each day's message within a day
    // of yesterday's set-aside one — and never reach the queue again.
    final seenContent = <String, List<DateTime>>{};
    void addContent(SmsMessage m) {
      if (m.body.trim().isEmpty) return;
      seenContent.putIfAbsent(_smsContentKey(m), () => []).add(m.date);
    }
    for (final sms in smsSuggestions) {
      addContent(sms.message);
    }
    for (final entry in smsHistory) {
      if (!entry.wasDuplicate) addContent(entry.message);
    }
    bool seenSameContent(SmsMessage m) =>
        (seenContent[_smsContentKey(m)] ?? const <DateTime>[]).any(
          (d) => d.difference(m.date).abs() <= sameSmsWindow,
        );
    final additions = <ParsedSms>[];
    // Twin index over queue + additions, extended as additions land:
    // scanning both lists for every inbox message made sync quadratic
    // in queue size, with a regex sender-normalize per comparison.
    final queuedTwins = <String, List<ParsedSms>>{};
    for (final sms in smsSuggestions) {
      queuedTwins.putIfAbsent(_twinKey(sms), () => []).add(sms);
    }
    bool queuedTwinOf(ParsedSms parsed) =>
        (queuedTwins[_twinKey(parsed)] ?? const <ParsedSms>[]).any(
          (other) => isTwinSms(other, parsed),
        );
    final newestFirst = messages.toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    // Repeat-looking messages, set aside recoverably below instead of
    // being dropped: a receiver/inbox copy and a second real deposit
    // with identical text cannot be told apart here, and only the
    // user can say which one this is.
    final duplicateSuspects = <ParsedSms>[];

    for (final message in newestFirst) {
      if (message.body.trim().isEmpty || !seenKeys.add(message.key)) continue;
      final normalizedBody = SmsParser.normalize(message.body).trim();
      if (normalizedBody.isEmpty) continue;

      final parsed = SmsParser.parse(
        message,
        extraRules: smsRules,
        disabledRuleIds: settings.disabledSmsRuleIds.toSet(),
      );
      if (!parsed.isTransaction) continue;

      // Banks sometimes send a second confirmation for the same payment,
      // and the receiver and an inbox sync can both deliver one SMS
      // under different timestamps. Keep only one suggestion when the
      // two provably describe the same event (same reference, same
      // balance or the same text) — including against already-reviewed
      // messages, whose twin would otherwise be queued as a fresh
      // payment in a later sync. Same-amount messages that cannot be
      // told apart are both kept and flagged instead. The set-aside
      // copy is recorded as a duplicate (visible, restorable), never
      // silently deleted: identical text within a day is also exactly
      // what a second real deposit of the same amount looks like.
      if (manualBodies.contains(normalizedBody) ||
          seenSameContent(message) ||
          queuedTwinOf(parsed) ||
          _isTwinOfHistory(parsed)) {
        duplicateSuspects.add(parsed);
        continue;
      }
      additions.add(parsed);
      addContent(message);
      queuedTwins.putIfAbsent(_twinKey(parsed), () => []).add(parsed);
    }

    if (duplicateSuspects.isNotEmpty) {
      _recordSmsDuplicates(duplicateSuspects);
    }
    if (additions.isEmpty) {
      if (duplicateSuspects.isNotEmpty) notifyListeners();
      return 0;
    }
    smsSuggestions = [...smsSuggestions, ...additions]
      ..sort((a, b) => b.message.date.compareTo(a.message.date));
    notifyListeners();
    return additions.length;
  }

  Future<void> _smsDuplicateWriteFuture = Future<void>.value();

  /// Wait for set-aside duplicate records to reach disk. Recording
  /// them does not block the (synchronous) inbox import; this exists
  /// for tests and lifecycle points that can afford to flush, like
  /// [flushPinAttempts].
  Future<void> flushSmsDuplicates() => _smsDuplicateWriteFuture;

  /// Record [suspects] as automatic duplicates: listed with the
  /// rejected messages and restorable to the review queue, so a
  /// repeat-looking message is recoverable instead of deleted. The
  /// history list is updated synchronously (the import path is
  /// synchronous and the user must be able to find the message at
  /// once); the disk write follows fire-and-forget in the root zone,
  /// like the PIN throttle write.
  void _recordSmsDuplicates(List<ParsedSms> suspects) {
    smsHistory = [
      for (final suspect in suspects)
        _smsHistoryEntry(suspect, SmsHistoryEntry.duplicateStatus),
      ...smsHistory,
    ]..sort((a, b) => b.reviewedAt.compareTo(a.reviewedAt));
    final currentStore = _store;
    if (currentStore == null) return;
    _smsDuplicateWriteFuture = Zone.root.run(() async {
      try {
        for (final suspect in suspects) {
          // The user may already have restored it to the queue;
          // writing the duplicate mark then would contradict them.
          if (smsSuggestions.any((s) => s.key == suspect.key)) continue;
          await currentStore.setSmsState(
            suspect.key,
            SmsHistoryEntry.duplicateStatus,
            history: _smsHistoryEntry(
              suspect,
              SmsHistoryEntry.duplicateStatus,
            ),
          );
          if (smsSuggestions.any((s) => s.key == suspect.key)) {
            await currentStore.deleteSmsState(suspect.key);
          }
        }
        if (identical(_store, currentStore)) {
          smsHistory = currentStore.loadSmsHistory();
        }
      } catch (_) {
        // The in-memory record stands for this session, and the
        // message is still in the inbox: a later sync sets it aside
        // again rather than it being lost.
      }
    });
    unawaited(_smsDuplicateWriteFuture);
  }

  /// Quiet probe of the notification permission (no system dialog).
  Future<bool> refreshNotificationPermission() async {
    bool granted;
    try {
      // Bounded: a wedged plugin call must never hang startup or a
      // settings screen waiting on this probe.
      granted = await _notificationPermissionProbe().timeout(
        _notificationProbeTimeout,
      );
    } catch (_) {
      // A platform without the plugin must never break startup or tests.
      granted = false;
    }
    // The deferred startup probe usually confirms the current value;
    // notifying anyway rebuilt the whole app for no change.
    if (granted != notificationPermissionGranted) {
      notificationPermissionGranted = granted;
      notifyListeners();
    }
    return notificationPermissionGranted;
  }

  /// Match an SMS to a customer using their bank identifiers.
  ///
  /// Nothing is preselected when the message did not come from a trusted
  /// bank sender, or when more than one customer matches.
  Customer? matchCustomerForSms(ParsedSms sms) {
    if (!sms.senderTrusted) return null;
    Customer? found;
    for (final c in activeCustomers) {
      if (c.bankIdentifiers.isEmpty) continue;
      if (SmsParser.matchesIdentifiers(sms, c.bankIdentifiers)) {
        if (found != null) return null;
        found = c;
      }
    }
    return found;
  }

  /// SMS approvals currently being written, by message key. A second
  /// tap while the first is still writing joins it instead of
  /// recording the payment twice.
  final Map<String, Future<Txn?>> _smsApprovalsInFlight = {};

  /// Approve an SMS as a transaction in the selected personal/business scope.
  ///
  /// When [renewSubscriptionTarget] or [newPlanTarget] is provided for a
  /// business income transaction with a selected customer, the customer's
  /// subscription is automatically renewed or created alongside the payment.
  ///
  /// Idempotent per message: the SMS key is the operation id, records
  /// get deterministic ids, and an already-approved message returns its
  /// original transaction. Double-taps, retries after a crash between
  /// the transaction write and the review-state write, and approving
  /// from a stale sheet therefore never double-record a payment.
  Future<Txn?> approveSms(
    ParsedSms sms, {
    Customer? customer,
    TxnKind? kind,
    String? categoryId,
    double? amount,
    required TxnScope scope,
    Subscription? renewSubscriptionTarget,
    Plan? newPlanTarget,
    String? note,
  }) {
    final inFlight = _smsApprovalsInFlight[sms.key];
    if (inFlight != null) return inFlight;
    final future = _approveSms(
      sms,
      customer: customer,
      kind: kind,
      categoryId: categoryId,
      amount: amount,
      scope: scope,
      renewSubscriptionTarget: renewSubscriptionTarget,
      newPlanTarget: newPlanTarget,
      note: note,
    );
    _smsApprovalsInFlight[sms.key] = future;
    future.then<void>(
      (_) {
        _smsApprovalsInFlight.remove(sms.key);
      },
      onError: (_) {
        _smsApprovalsInFlight.remove(sms.key);
      },
    );
    return future;
  }

  Future<Txn?> _approveSms(
    ParsedSms sms, {
    Customer? customer,
    TxnKind? kind,
    String? categoryId,
    double? amount,
    required TxnScope scope,
    Subscription? renewSubscriptionTarget,
    Plan? newPlanTarget,
    String? note,
  }) async {
    // Inbox messages must match a bank rule, but a pasted message is an
    // explicit user decision: it may be recorded even when no rule matched.
    if (!sms.isTransaction && !sms.manual) return null;

    // Already reviewed on this device: approving again must not record
    // a second transaction. Return the original where it is known.
    final priorStatus = store.loadSmsState()[sms.key];
    if (priorStatus == SmsHistoryEntry.approvedStatus) {
      smsSuggestions = smsSuggestions.where((e) => e.key != sms.key).toList();
      await _rejectQueuedTwinsOf(sms);
      final history = smsHistory.where((e) => e.key == sms.key).firstOrNull;
      final txnId =
          history?.transactionId ?? _operationRecordId('sms:${sms.key}', 'txn');
      for (final t in transactions) {
        if (t.id == txnId) return t;
      }
      final raw = store.transactions.get(txnId);
      if (raw is Map) {
        return Txn.fromMap(Map<String, dynamic>.from(raw));
      }
      return null;
    }
    if (priorStatus == SmsHistoryEntry.rejectedStatus ||
        priorStatus == SmsHistoryEntry.duplicateStatus) {
      return null;
    }

    final cust = scope == TxnScope.business
        ? (customer ?? matchCustomerForSms(sms))
        : null;
    final suggestedKind = sms.direction == SmsDirection.deposit
        ? (scope == TxnScope.business && cust != null && balanceOf(cust) > 0.5
              ? TxnKind.receive
              : TxnKind.income)
        : (scope == TxnScope.business && cust != null && balanceOf(cust) < -0.5
              ? TxnKind.payablePayment
              : TxnKind.expense);
    var k = kind ?? suggestedKind;
    if (scope == TxnScope.personal &&
        k != TxnKind.income &&
        k != TxnKind.expense) {
      k = suggestedKind;
    }

    final categoryKind = switch (k) {
      TxnKind.expense => TxnKind.expense,
      TxnKind.income || TxnKind.receive => TxnKind.income,
      _ => null,
    };
    var cat = categoryId;
    if (categoryKind != null) {
      final categoriesForScope = categoriesOf(categoryKind, scope: scope);
      if (cat == null || !categoriesForScope.any((c) => c.id == cat)) {
        cat = defaultCategoryId(categoryKind, scope: scope);
      }
    }

    final cur = sms.currency;
    final finalAmount = amount ?? sms.amount;
    if (!finalAmount.isFinite || finalAmount <= 0) return null;
    final customNote = note?.trim() ?? '';
    final resolvedNote = customNote.isNotEmpty ? customNote : _smsNote(sms);

    // If this is a business income for a customer and a subscription renewal
    // or new plan creation was selected, record the subscription + payment.
    //
    // The sale price is the plan's / previous subscription's price, and
    // the SMS amount is only what was *received*. Recording the price as
    // the amount paid — the old behaviour — silently wrote off the rest
    // of a partial payment: pay half of a 300,000 renewal and the other
    // half vanished instead of staying as customer debt. An overpayment
    // likewise stays as customer credit. Price and payment keep their
    // own currencies, so a toman payment against a USDT plan converts
    // through the recorded rates instead of repricing the plan.
    if (scope == TxnScope.business &&
        cust != null &&
        k == TxnKind.income &&
        (renewSubscriptionTarget != null || newPlanTarget != null)) {
      Subscription sub;
      if (renewSubscriptionTarget != null) {
        // The previous subscription's own price: a later plan price change
        // must not invent a debt for a customer who paid in full.
        sub = await renewSubscription(
          renewSubscriptionTarget,
          saleDate: sms.message.date,
          price: renewSubscriptionTarget.amount,
          received: finalAmount,
          currencyCode: renewSubscriptionTarget.currency,
          receiveCurrency: cur,
          categoryId: cat,
          note: customNote,
          operationId: 'sms:${sms.key}',
        );
      } else {
        final plan = newPlanTarget!;
        final startDate = J.dateOnly(sms.message.date);
        final endDate = plan.endFrom(startDate);
        sub = await sellSubscription(
          customer: cust,
          plan: plan,
          title: plan.name,
          price: plan.price,
          currencyCode: plan.currency,
          start: startDate,
          end: endDate,
          saleDate: sms.message.date,
          received: finalAmount,
          receiveCurrency: cur,
          note: resolvedNote,
          categoryId: cat,
          operationId: 'sms:${sms.key}',
        );
      }
      var recordedTxn = transactions.firstWhere(
        (t) => t.subscriptionId == sub.id && t.kind == TxnKind.receive,
        orElse: () => transactions.firstWhere(
          (t) => t.subscriptionId == sub.id,
          orElse: () => transactions.first,
        ),
      );
      if (customNote.isNotEmpty && recordedTxn.note != customNote) {
        recordedTxn = recordedTxn.copyWith(note: customNote);
        await store.putTxn(recordedTxn);
        transactions = [
          for (final t in transactions)
            if (t.id == recordedTxn.id) recordedTxn else t,
        ];
      }
      await store.setSmsState(
        sms.key,
        SmsHistoryEntry.approvedStatus,
        history: _smsHistoryEntry(
          sms,
          SmsHistoryEntry.approvedStatus,
          transactionId: recordedTxn.id,
        ),
      );
      smsSuggestions = smsSuggestions.where((e) => e.key != sms.key).toList();
      await _rejectQueuedTwinsOf(sms);
      smsHistory = store.loadSmsHistory();
      notifyListeners();
      return recordedTxn;
    }

    // Deterministic id: if a previous attempt wrote the transaction
    // but died before marking the SMS approved, this retry reuses that
    // row instead of adding a duplicate payment.
    final txnId = _operationRecordId('sms:${sms.key}', 'txn');
    final existingRaw = store.transactions.get(txnId);
    final txn = existingRaw is Map
        ? Txn.fromMap(Map<String, dynamic>.from(existingRaw))
        : Txn(
            id: txnId,
            kind: k,
            amount: finalAmount,
            currency: cur,
            rateToBase: settings.currency(cur).rateToBase,
            date: sms.message.date,
            categoryId: categoryKind == null ? null : cat,
            customerId: cust?.id,
            credit: false,
            scope: scope,
            note: resolvedNote,
            createdAt: DateTime.now(),
          );
    if (existingRaw == null) await store.putTxn(txn);
    await store.setSmsState(
      sms.key,
      SmsHistoryEntry.approvedStatus,
      history: _smsHistoryEntry(
        sms,
        SmsHistoryEntry.approvedStatus,
        transactionId: txn.id,
      ),
    );
    if (!transactions.any((t) => t.id == txn.id)) {
      transactions = [...transactions, txn]
        ..sort((a, b) => b.date.compareTo(a.date));
    }
    smsSuggestions = smsSuggestions.where((e) => e.key != sms.key).toList();
    await _rejectQueuedTwinsOf(sms);
    smsHistory = store.loadSmsHistory();
    notifyListeners();
    return txn;
  }

  /// Reject a suggestion (it will no longer be displayed). Its queued
  /// twins are the same event and are rejected with it, so the duplicate
  /// confirmation does not linger as a separate card.
  Future<void> rejectSms(ParsedSms sms) async {
    await store.setSmsState(
      sms.key,
      SmsHistoryEntry.rejectedStatus,
      history: _smsHistoryEntry(sms, SmsHistoryEntry.rejectedStatus),
    );
    smsSuggestions = smsSuggestions.where((e) => e.key != sms.key).toList();
    await _rejectQueuedTwinsOf(sms);
    smsHistory = store.loadSmsHistory();
    notifyListeners();
  }

  /// Reject all suggestions.
  Future<void> rejectAllSms() async {
    for (final sms in smsSuggestions) {
      await store.setSmsState(
        sms.key,
        SmsHistoryEntry.rejectedStatus,
        history: _smsHistoryEntry(sms, SmsHistoryEntry.rejectedStatus),
      );
    }
    smsSuggestions = [];
    smsHistory = store.loadSmsHistory();
    notifyListeners();
  }

  /// Restore a previously rejected SMS back to the review queue.
  Future<void> restoreRejectedSms(SmsHistoryEntry entry) async {
    // Only a rejected message may come back; resurrecting an approved
    // one would invite recording the same payment twice.
    if (store.loadSmsState()[entry.key] == SmsHistoryEntry.approvedStatus) {
      return;
    }
    // A record whose text was removed by the retention limit cannot be
    // reviewed again.
    if (entry.message.body.trim().isEmpty) return;
    await store.deleteSmsState(entry.key);
    final parsed = SmsParser.parse(
      entry.message,
      extraRules: smsRules,
      disabledRuleIds: settings.disabledSmsRuleIds.toSet(),
    );
    var queued = parsed.isTransaction ? parsed : parsed.asManual();
    // A message the app set aside as a duplicate comes back because the
    // user says it is a payment of its own: never collapse it again.
    if (entry.wasDuplicate) queued = queued.copyWith(restored: true);
    // A rejected message's twin may already be queued; one card for the
    // event is enough.
    if (!smsSuggestions.any((s) => s.key == queued.key) &&
        (entry.wasDuplicate || !smsSuggestions.any(isTwinSmsOf(queued)))) {
      smsSuggestions = [queued, ...smsSuggestions]
        ..sort((a, b) => b.message.date.compareTo(a.message.date));
    }
    smsHistory = store.loadSmsHistory();
    notifyListeners();
  }

  SmsHistoryEntry _smsHistoryEntry(
    ParsedSms sms,
    String status, {
    String? transactionId,
  }) => SmsHistoryEntry(
    key: sms.key,
    message: sms.message,
    status: status,
    bankName: sms.bankName,
    amount: sms.amount,
    currency: sms.currency,
    direction: sms.direction,
    reviewedAt: DateTime.now(),
    transactionId: transactionId,
  );

  // ---------------------------------------------------------
  // Duplicate SMS collapse
  // ---------------------------------------------------------

  /// Banks such as Blu/Sina send a second confirmation message seconds after
  /// the transaction SMS (charge notice, balance echo…). Both parse into
  /// suggestions for the *same* real-world event, so recording one left its
  /// twin sitting in the review queue forever.
  ///
  /// Amount + sender + time alone is not enough to call two messages the
  /// same event: a VPN seller routinely receives the same plan price from
  /// two customers within a minute. Messages are collapsed only when they
  /// also share the bank's reference number or the reported balance, or
  /// are word-for-word identical; a different reference or balance proves
  /// two separate payments. Anything in between is kept and flagged as a
  /// possible duplicate for the user to decide.
  static const Duration twinWindow = Duration(minutes: 2);

  /// How far apart the same SMS text from the same sender may be dated
  /// (receiver vs. inbox timestamps) and still be treated as one message.
  static const Duration sameSmsWindow = Duration(hours: 24);

  static String _smsContentKey(SmsMessage m) {
    final sender = m.address.toUpperCase().replaceAll(
      RegExp(r'[\s\-+()]'),
      '',
    );
    return '$sender|${SmsParser.normalize(m.body).trim()}';
  }

  static String _twinKeyOf(
    String address,
    SmsDirection direction,
    double amount,
    String currency,
  ) {
    // Sender ids arrive in several spellings for one bank ("BLU-BANK",
    // "Blu Bank", "+98..."): compare without case or separators. The
    // amount is exact to the cent and the currency is part of the key —
    // rounding to whole units made 10.40 USD and 10.60 USD "twins", and
    // a same-number amount in another currency matched too.
    final sender = address.toUpperCase().replaceAll(RegExp(r'[\s\-+()]'), '');
    return '$sender|${direction.name}|$currency|${(amount * 100).round()}';
  }

  static String _twinKey(ParsedSms s) =>
      _twinKeyOf(s.message.address, s.direction, s.amount, s.currency);

  static String _historyTwinKey(SmsHistoryEntry e) =>
      _twinKeyOf(e.message.address, e.direction, e.amount, e.currency);

  static final Map<String, ({String? reference, String? balance})>
  _discriminatorCache = {};

  static ({String? reference, String? balance}) _discriminatorsOf(
    SmsMessage m,
  ) {
    if (_discriminatorCache.length > 4000) _discriminatorCache.clear();
    return _discriminatorCache.putIfAbsent(
      m.key,
      () => SmsParser.discriminatorsOf(m.body),
    );
  }

  /// How two messages with the same sender/direction/amount key, close in
  /// time, relate: provably the same event, provably different, or unknown.
  static _TwinRelation _relation(SmsMessage a, SmsMessage b) {
    if (a.key == b.key) return _TwinRelation.distinct;
    if (a.date.difference(b.date).abs() > twinWindow) {
      return _TwinRelation.distinct;
    }
    final da = _discriminatorsOf(a);
    final db = _discriminatorsOf(b);
    if (da.reference != null && db.reference != null) {
      return da.reference == db.reference
          ? _TwinRelation.same
          : _TwinRelation.distinct;
    }
    if (da.balance != null && db.balance != null) {
      return da.balance == db.balance
          ? _TwinRelation.same
          : _TwinRelation.distinct;
    }
    final bodyA = SmsParser.normalize(a.body).trim();
    if (bodyA.isNotEmpty && bodyA == SmsParser.normalize(b.body).trim()) {
      return _TwinRelation.same;
    }
    return _TwinRelation.possible;
  }

  static _TwinRelation _relationOf(ParsedSms a, ParsedSms b) {
    if (a.restored || b.restored) return _TwinRelation.distinct;
    if (_twinKey(a) != _twinKey(b)) return _TwinRelation.distinct;
    return _relation(a.message, b.message);
  }

  /// Whether two suggestions provably describe the same real-world event
  /// (same sender, direction and amount within [twinWindow], plus the same
  /// reference, balance or text) while being distinct messages — the
  /// signature of a duplicate confirmation SMS.
  static bool isTwinSms(ParsedSms a, ParsedSms b) =>
      _relationOf(a, b) == _TwinRelation.same;

  /// Whether [s] looks like it could repeat another queued or reviewed
  /// message (same sender, direction and amount within [twinWindow]) but
  /// nothing proves it either way. Shown as a "possible duplicate" badge;
  /// never acted on automatically.
  bool isPossibleDuplicateSms(ParsedSms s) {
    if (s.restored) return false;
    final key = _twinKey(s);
    for (final other in smsSuggestions) {
      if (_twinKey(other) != key) continue;
      if (_relationOf(s, other) == _TwinRelation.possible) return true;
    }
    _ensureTwinHistoryIndex();
    for (final e in _twinHistoryIndex[key] ?? const <SmsHistoryEntry>[]) {
      if (e.message.body.trim().isEmpty) continue;
      if (_relation(s.message, e.message) == _TwinRelation.possible) {
        return true;
      }
    }
    return false;
  }

  /// Whether [s] is the twin of an already-reviewed message. Checking only
  /// the live queue — the old behaviour — left a hole: once the first
  /// message was approved and left the queue, its confirmation twin
  /// arriving in a later sync matched nothing and was queued (and could
  /// be recorded) as a second payment.
  // History only ever changes by list replacement, so identity is a
  // sound cache key; the index turns each twin check from a full
  // history scan (with a regex per entry) into one bucket lookup.
  List<SmsHistoryEntry>? _twinHistorySource;
  Map<String, List<SmsHistoryEntry>> _twinHistoryIndex = const {};

  void _ensureTwinHistoryIndex() {
    if (identical(_twinHistorySource, smsHistory)) return;
    _twinHistorySource = smsHistory;
    final index = <String, List<SmsHistoryEntry>>{};
    for (final e in smsHistory) {
      index.putIfAbsent(_historyTwinKey(e), () => []).add(e);
    }
    _twinHistoryIndex = index;
  }

  bool _isTwinOfHistory(ParsedSms s) {
    if (s.restored) return false;
    _ensureTwinHistoryIndex();
    return (_twinHistoryIndex[_twinKey(s)] ?? const <SmsHistoryEntry>[]).any(
      (e) =>
          e.message.body.trim().isNotEmpty &&
          _relation(s.message, e.message) == _TwinRelation.same,
    );
  }

  /// Keeps the first of each twin pair; callers mark the collapsed
  /// duplicates (as [SmsHistoryEntry.duplicateStatus]) so later syncs never
  /// resurrect them, while the user can still find and restore them.
  static List<ParsedSms> collapseTwins(List<ParsedSms> list) {
    final kept = <ParsedSms>[];
    final keptByTwinKey = <String, List<ParsedSms>>{};
    for (final s in list) {
      final twinKey = _twinKey(s);
      final bucket = keptByTwinKey[twinKey] ?? const <ParsedSms>[];
      if (bucket.any((other) => isTwinSms(other, s))) continue;
      kept.add(s);
      keptByTwinKey.putIfAbsent(twinKey, () => []).add(s);
    }
    return kept;
  }

  static bool Function(ParsedSms) isTwinSmsOf(ParsedSms s) =>
      (other) => isTwinSms(s, other);

  /// Persist [twins] as automatic duplicates and drop them from the queue.
  /// Without the persisted mark, the next inbox sync would resurrect a
  /// twin whose original has already been reviewed. They are recorded as
  /// [SmsHistoryEntry.duplicateStatus], not as a rejection the user made,
  /// and can be returned to the queue from the review history.
  Future<void> _rejectTwins(Iterable<ParsedSms> twins) async {
    final list = twins.toList();
    if (list.isEmpty) return;
    final states = store.loadSmsState();
    for (final twin in list) {
      final prior = states[twin.key];
      if (prior == SmsHistoryEntry.approvedStatus ||
          prior == SmsHistoryEntry.rejectedStatus) {
        continue;
      }
      await store.setSmsState(
        twin.key,
        SmsHistoryEntry.duplicateStatus,
        history: _smsHistoryEntry(twin, SmsHistoryEntry.duplicateStatus),
      );
    }
    final keys = {for (final t in list) t.key};
    smsSuggestions = smsSuggestions
        .where((e) => !keys.contains(e.key))
        .toList();
    smsHistory = store.loadSmsHistory();
  }

  /// After [sms] is reviewed, its queued twins describe the same event:
  /// set them aside so they cannot be recorded as a second payment.
  Future<void> _rejectQueuedTwinsOf(ParsedSms sms) =>
      _rejectTwins(smsSuggestions.where(isTwinSmsOf(sms)));

  // ---------------------------------------------------------
  // SMS text retention
  // ---------------------------------------------------------

  /// Days the text of reviewed bank SMS is kept on this device (0 =
  /// forever, the default; deletion is opt-in). Review status,
  /// amounts and recorded transactions stay either way.
  int get smsBodyRetentionDays => _store?.smsBodyRetentionDays() ??
      LocalStore.defaultSmsBodyRetentionDays;

  Future<void> setSmsBodyRetentionDays(int days) async {
    await store.setSmsBodyRetentionDays(days);
    final pruned = await store.pruneSmsBodies();
    if (pruned > 0) smsHistory = store.loadSmsHistory();
    notifyListeners();
  }

  void _scheduleSmsBodyPrune(LocalStore s) {
    // Root zone, like the PIN throttle write: a Hive write started in a
    // widget test's fake async zone would never complete.
    unawaited(
      Zone.root.run(() async {
        try {
          final pruned = await s.pruneSmsBodies();
          if (pruned > 0 && identical(_store, s)) {
            smsHistory = s.loadSmsHistory();
            notifyListeners();
          }
        } catch (_) {
          // Retention is housekeeping; it must never break loading.
        }
      }),
    );
  }

  /// Clear the review history so the queue starts empty.
  Future<void> resetSmsState() async {
    await store.clearSmsState();
    smsSuggestions = [];
    smsHistory = [];
    notifyListeners();
  }

  Future<void> addSmsRule(BankRule rule) async {
    await store.putSmsRule(rule);
    await reload();
    await _refreshPendingSms();
  }

  /// Reset a customized built-in bank rule back to its factory defaults.
  Future<void> resetBuiltinSmsRule(String id) async {
    await store.deleteSmsRule(id);
    await reload();
    await _refreshPendingSms();
  }

  Future<void> deleteSmsRule(String id) async {
    await store.deleteSmsRule(id);
    final disabledRuleIds = settings.disabledSmsRuleIds
        .where((ruleId) => ruleId != id)
        .toList();
    if (disabledRuleIds.length != settings.disabledSmsRuleIds.length) {
      await updateSettings(
        settings.copyWith(disabledSmsRuleIds: disabledRuleIds),
      );
    }
    await reload();
    await _refreshPendingSms();
  }

  static String _smsNote(ParsedSms sms) {
    final parts = <String>[];
    if (sms.bankName != null && sms.bankName!.isNotEmpty) {
      parts.add(sms.bankName!.tr);
    }
    if (sms.cardMask != null && sms.cardMask!.isNotEmpty) {
      parts.add('Card {card}'.trArgs({'card': sms.cardMask}));
    }
    if (sms.reference != null && sms.reference!.isNotEmpty) {
      parts.add('Reference {reference}'.trArgs({'reference': sms.reference}));
    }
    if (parts.isEmpty) parts.add('Imported from SMS'.tr);
    return parts.join(' · ');
  }

  // ---------------- Backups ----------------
  Map<String, dynamic> exportData() => store.exportAll();

  /// Restore a backup. Returns what had to be repaired to load it (see
  /// [RestoreReport]); [lastRestoreReport] keeps it for the UI.
  Future<RestoreReport> importData(Map<String, dynamic> data) async {
    final report = await store.importAll(data);
    lastRestoreReport = report;
    // The queued suggestions were parsed against the pre-restore
    // customers/rules and may already be recorded in the restored
    // ledger; drop the stale queue. The persisted review state
    // (anti-duplicate) is preserved by the store, so a fresh inbox
    // sync will not resurrect reviewed messages either.
    smsSuggestions = [];
    await reload();
    // The restore left a safety copy of the pre-restore ledger as an
    // undo; Settings shows it (and can delete it) from this cache.
    await refreshSafetyCopyInfo();
    // Scheduled notifications follow the restored settings and
    // contacts: the daily reminder is (re)armed or cancelled, and
    // payment-promise reminders are re-armed.
    if (settings.dailyReminder) {
      await scheduleDailyReminder();
    } else {
      await cancelDailyReminder();
    }
    await reschedulePaymentPromises();
    return report;
  }

  /// Repairs made by the latest restore in this session, if any.
  RestoreReport? lastRestoreReport;

  /// Records skipped at load because they could not be decoded. They
  /// stay on disk and in exports; the UI should warn when non-empty.
  List<QuarantinedRecord> get quarantinedRecords => store.quarantined;

  /// Set when startup rolled back an interrupted restore/wipe/demo load.
  String? get recoveredInterruptedOperation =>
      _store?.recoveredInterruptedOperation;

  /// Legacy refunds from before the refund-semantics change. The
  /// migration deliberately did not guess whether each was cash handed
  /// back or a debt cancellation, so they are unchanged and listed for
  /// the user to review; editing (or deleting) one clears it.
  List<Txn> get legacyRefundsToReview {
    final ids = store.loadLegacyRefundReviewIds().toSet();
    if (ids.isEmpty) return const [];
    return transactions.where((t) => ids.contains(t.id)).toList();
  }

  /// When and why the latest safety copy was taken, or null. Cached
  /// for the Settings tile (reading it opens a Hive box, so it must not
  /// happen on every rebuild); refreshed after every operation that
  /// creates or deletes the copy, and on demand via
  /// [refreshSafetyCopyInfo].
  ({String reason, DateTime at})? safetyCopy;

  Future<void> refreshSafetyCopyInfo() async {
    if (_store == null) return;
    // Best effort: this only feeds a Settings tile, so a failed read
    // keeps the previous cache instead of surfacing as an error.
    final ({String reason, DateTime at})? info;
    try {
      info = await store.safetyCopyInfo();
    } catch (_) {
      return;
    }
    if (info?.reason != safetyCopy?.reason || info?.at != safetyCopy?.at) {
      safetyCopy = info;
      notifyListeners();
    }
  }

  /// When and why the latest safety copy (the pre-restore undo; a
  /// wipe/demo copy is deleted when the operation succeeds) was made,
  /// or null.
  Future<({String reason, DateTime at})?> safetyCopyInfo() =>
      store.safetyCopyInfo();

  /// Undo the last restore from the safety copy.
  Future<bool> restoreSafetyCopy() async {
    final ok = await store.restoreSafetyCopy();
    if (ok) {
      smsSuggestions = [];
      await reload();
    }
    await refreshSafetyCopyInfo();
    return ok;
  }

  /// Delete the safety copy, giving up the pre-restore undo.
  Future<void> deleteSafetyCopy() async {
    await store.deleteSafetyCopy();
    safetyCopy = null;
    notifyListeners();
  }

  Future<void> wipeAll() async {
    await store.clearAll(reason: 'wipe');
    safetyCopy = null;
    await reload();
  }

  /// Sample data for quick testing and the GitHub demo.
  Future<void> loadDemoData() async {
    // Preserve user-entered settings (including setupDone and the opening balance)
    // when replacing transactions with sample data.
    final settingsToKeep = settings;
    await store.clearAll(reason: 'demo');
    safetyCopy = null;
    await store.saveSettings(settingsToKeep);

    // Synchronize memory with the database: clearAll() deletes data, and
    // default categories and plans are recreated with new IDs.
    // Without this reload, in-memory lists still point to deleted records
    // and can create orphaned transactions.
    await reload();

    final rnd = Random(1405);
    final names = [
      'Alex Morgan',
      'Maya Carter',
      'Daniel Kim',
      'Sara Reed',
      'Ryan Brooks',
      'Nora Taylor',
      'Ethan Clark',
      'Emma Wilson',
    ];

    // If the database has no plans, save the defaults so
    // subscriptions can reference a valid plan and renewals continue to work.
    var planList = plans;
    if (planList.isEmpty) {
      for (final p in LocalStore.defaultPlans()) {
        await store.putPlan(p);
      }
      await reload();
      planList = plans;
    }

    // Keep customers created in this run for later references.
    final createdCustomers = <Customer>[];
    final now = J.today;

    for (var i = 0; i < names.length; i++) {
      final c = Customer(
        id: LocalStore.newId(),
        name: names[i],
        phone: '0912000010$i',
        note: i == 0 ? 'Long-time customer; usually pays with USDT' : '',
        openingBalance: i == 3 ? 250000 : 0,
        createdAt: J.addDays(now, -200),
      );
      await store.putCustomer(c);
      createdCustomers.add(c);

      var start = J.addDays(now, -(30 * 5) + i * 3);
      for (var k = 0; k < 5; k++) {
        final plan = planList[rnd.nextInt(planList.length)];
        final end = plan.endFrom(start);
        final sub = Subscription(
          id: LocalStore.newId(),
          customerId: c.id,
          planId: plan.id,
          planName: plan.name,
          startDate: J.dateOnly(start),
          endDate: J.dateOnly(end),
          amount: plan.price,
          currency: plan.currency,
          deviceCount: 1 + rnd.nextInt(2),
          createdAt: start,
          dataLimitGb: plan.dataLimitGb,
        );
        await store.putSubscription(sub);
        await store.putTxn(
          Txn(
            id: LocalStore.newId(),
            kind: TxnKind.income,
            amount: plan.price,
            currency: plan.currency,
            rateToBase: _rateOf(plan.currency),
            date: J.dateOnly(start),
            categoryId: defaultIncomeCategoryId,
            customerId: c.id,
            subscriptionId: sub.id,
            credit: true,
            note: 'Sale: {plan}'.trArgs({'plan': plan.name.tr}),
            createdAt: start,
          ),
        );
        final paid = rnd.nextDouble();
        if (paid < 0.75) {
          final amount = paid < 0.45
              ? plan.price
              : (plan.price / 2).roundToDouble();
          await store.putTxn(
            Txn(
              id: LocalStore.newId(),
              kind: TxnKind.receive,
              amount: amount,
              currency: plan.currency,
              rateToBase: _rateOf(plan.currency),
              date: J.addDays(start, 1 + rnd.nextInt(12)),
              customerId: c.id,
              note: amount == plan.price ? 'Paid in full' : 'Partial payment',
              createdAt: start,
            ),
          );
        }
        start = J.addDays(end, 1);
        if (start.isAfter(now)) break;
      }
    }

    // Fixed monthly expenses.
    const expenses = <String, double>{
      'Server / VPS purchase': 4200000,
      'Domain and SSL': 650000,
      'Control panel and license': 1800000,
      'Advertising and marketing': 900000,
      'Internet and work tools': 400000,
    };
    for (var m = 0; m < 6; m++) {
      for (final e in expenses.entries) {
        final cat = categoriesOf(TxnKind.expense)
            .where((c) => c.name == e.key)
            .toList();
        await store.putTxn(
          Txn(
            id: LocalStore.newId(),
            kind: TxnKind.expense,
            amount: e.value * (0.85 + rnd.nextDouble() * 0.3),
            currency: 'IRT',
            rateToBase: 1,
            date: J.addDays(J.addMonths(now, -m), -rnd.nextInt(20)),
            categoryId: cat.isEmpty ? defaultExpenseCategoryId : cat.first.id,
            note: e.key,
            createdAt: now,
          ),
        );
      }
    }

    // Add a few USDT and USD sales to demonstrate multiple currencies.
    for (final cur in ['USD', 'USDT']) {
      if (settings.currencies.any((c) => c.code == cur) &&
          createdCustomers.isNotEmpty) {
        final c = createdCustomers[rnd.nextInt(createdCustomers.length)];
        await store.putTxn(
          Txn(
            id: LocalStore.newId(),
            kind: TxnKind.income,
            amount: 15,
            currency: cur,
            rateToBase: _rateOf(cur),
            date: J.addDays(now, -rnd.nextInt(40)),
            categoryId: defaultIncomeCategoryId,
            customerId: c.id,
            credit: false,
            note: 'Configuration sale (paid in {currency})'.trArgs({
              'currency': cur,
            }),
            createdAt: now,
          ),
        );
      }
    }

    // ---------- Personal finance sample data ----------
    final personalExp = <String, double>{
      'Food and dining': 380000,
      'Transport and fuel': 120000,
      'Utilities (water, electricity, gas)': 450000,
      'Internet and mobile top-up': 200000,
      'Leisure and entertainment': 150000,
      'Personal shopping and clothing': 600000,
    };
    for (final e in personalExp.entries) {
      final cat = categoriesOf(
        TxnKind.expense,
        scope: TxnScope.personal,
      ).where((c) => c.name == e.key).toList();
      final count = 2 + rnd.nextInt(4);
      for (var k = 0; k < count; k++) {
        await store.putTxn(
          Txn(
            id: LocalStore.newId(),
            kind: TxnKind.expense,
            amount: e.value * (0.4 + rnd.nextDouble() * 1.2),
            currency: 'IRT',
            rateToBase: 1,
            date: J.addDays(now, -rnd.nextInt(40)),
            categoryId: cat.isEmpty ? null : cat.first.id,
            note: e.key,
            scope: TxnScope.personal,
            createdAt: now,
          ),
        );
      }
    }

    // Monthly salary (personal income).
    final salaryCat = categoriesOf(
      TxnKind.income,
      scope: TxnScope.personal,
    ).where((c) => c.name == 'Salary').toList();
    for (var m = 0; m < 3; m++) {
      await store.putTxn(
        Txn(
          id: LocalStore.newId(),
          kind: TxnKind.income,
          amount: 25000000,
          currency: 'IRT',
          rateToBase: 1,
          date: J.toDate(
            J.of(J.addMonths(now, -m)).year,
            J.of(J.addMonths(now, -m)).month,
            28,
          ),
          categoryId: salaryCat.isEmpty ? null : salaryCat.first.id,
          note: 'Monthly salary'.tr,
          scope: TxnScope.personal,
          createdAt: now,
        ),
      );
    }

    // A sample food budget.
    final foodCat = categoriesOf(
      TxnKind.expense,
      scope: TxnScope.personal,
    ).where((c) => c.name.toLowerCase().contains('food')).toList();
    if (foodCat.isNotEmpty) {
      await store.putBudget(
        Budget(
          id: LocalStore.newId(),
          categoryId: foodCat.first.id,
          limit: 3000000,
        ),
      );
    }

    // A sample recurring rule that started last month.
    final rentCat = categoriesOf(
      TxnKind.expense,
      scope: TxnScope.personal,
    ).where((c) => c.name.toLowerCase().contains('housing')).toList();
    // Set lastPosted to today so loading sample data does not suddenly
    // create several rent transactions (the next one is posted automatically next month).
    await store.putRecurring(
      RecurringRule(
        id: LocalStore.newId(),
        title: 'Home rent'.tr,
        amount: 8000000,
        categoryId: rentCat.isEmpty ? null : rentCat.first.id,
        period: RecurringPeriod.monthly,
        dayOfMonth: 5,
        startDate: J.addMonths(now, -1),
        lastPosted: now,
      ),
    );

    await reload();
  }
}

/// A Jalali month range.
class DateTimeRangeOfMonth {
  final DateTime start;
  final DateTime end;
  final int year;
  final int month;

  const DateTimeRangeOfMonth({
    required this.start,
    required this.end,
    required this.year,
    required this.month,
  });
}

/// How two same-sender, same-amount SMS relate (see AppRepository.twinWindow).
enum _TwinRelation { same, distinct, possible }
