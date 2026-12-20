import 'dart:async' show TimeoutException;

import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../core/sms/bank_rules.dart';
import '../core/sms/sms_models.dart';
import 'models.dart';

/// What a restore had to repair to load a backup.
///
/// Restore rejects a file only for structural corruption (bad types,
/// amounts, dates, enums, a subscription without its customer). An
/// optional reference that no longer resolves — a budget on a deleted
/// category, a recurring rule for a deleted contact, a transaction in a
/// currency that was removed — is repaired instead, because the app's own
/// delete paths could produce exactly those files and a backup that
/// cannot be restored is no backup at all. Each repair is counted here
/// (English message → count) so the user can be told.
class RestoreReport {
  const RestoreReport({this.repairs = const {}});

  final Map<String, int> repairs;

  bool get hadRepairs => repairs.isNotEmpty;

  int get repairedCount => repairs.values.fold(0, (a, b) => a + b);

  @override
  String toString() => repairs.entries
      .map((e) => '${e.key}: ${e.value}')
      .join('\n');
}

/// A stored record that could not be decoded and was skipped at load.
/// The raw record stays on disk untouched (and is carried in exports),
/// so nothing is lost while the rest of the ledger stays usable.
class QuarantinedRecord {
  const QuarantinedRecord({
    required this.box,
    required this.key,
    required this.error,
    required this.raw,
  });

  final String box;
  final String key;
  final String error;
  final Object? raw;
}

/// Reports the current startup stage (a stable machine-readable id
/// such as `hive-init`, `box:customers`, or `seeding`) so the loading
/// screen can show exactly where startup is waiting.
typedef StartupStageReporter = void Function(String stage);

/// Local storage layer built on Hive.
/// Three primary boxes plus the settings box.
class LocalStore {
  static const boxCustomers = 'customers';
  static const boxSubscriptions = 'subscriptions';
  static const boxTransactions = 'transactions';
  static const boxCategories = 'categories';
  static const boxPlans = 'plans';
  static const boxMeta = 'meta';
  // The v2 box uses compact SHA-256 message keys. The legacy box is left
  // untouched so a damaged review cache cannot block the ledger database.
  static const boxSmsState = 'sms_state_v2';
  static const boxSmsRules = 'sms_rules';
  static const boxBudgets = 'budgets';
  static const boxRecurring = 'recurring';
  static const boxQuick = 'quick_expenses';

  final Box customers;
  final Box subscriptions;
  final Box transactions;
  final Box categories;
  final Box plans;
  final Box meta;
  final Box smsState;
  final Box smsRules;
  final Box budgets;
  final Box recurring;
  final Box quickExpenses;

  LocalStore._({
    required this.customers,
    required this.subscriptions,
    required this.transactions,
    required this.categories,
    required this.plans,
    required this.meta,
    required this.smsState,
    required this.smsRules,
    required this.budgets,
    required this.recurring,
    required this.quickExpenses,
  });

  static const _uuid = Uuid();

  /// Records skipped at load because they could not be decoded, keyed
  /// by `box/key`. See [QuarantinedRecord].
  final Map<String, QuarantinedRecord> _quarantine = {};

  List<QuarantinedRecord> get quarantined =>
      List.unmodifiable(_quarantine.values);

  /// Set when startup found an interrupted restore/wipe/demo load and
  /// rolled the ledger back to the safety copy taken before it. Holds
  /// the operation name (`restore`, `wipe`, `demo`).
  String? recoveredInterruptedOperation;

  static String newId() => _uuid.v4();

  /// How long one startup stage (Hive init, one box, seeding) may
  /// take before startup surfaces a named, retryable error instead
  /// of an endless spinner. Timing out never abandons the stage:
  /// hive_ce joins a same-name `openBox` to the attempt already in
  /// flight (`_openingBoxes` in hive_impl.dart), and boxes that did
  /// open return instantly on retry, so a retry can never race a
  /// second open against the first or touch stored data.
  static const Duration defaultStageTimeout = Duration(seconds: 20);

  static Future<Box> _openBox(String name, Duration stageTimeout) async {
    try {
      return await Hive.openBox(name).timeout(
        stageTimeout,
        onTimeout: () => throw TimeoutException(
          'Opening Hive box "$name" took too long. '
          'Your data has not been changed.',
          stageTimeout,
        ),
      );
    } catch (error, stackTrace) {
      if (error is TimeoutException) rethrow;
      Error.throwWithStackTrace(
        StateError('Opening Hive box "$name" failed: $error'),
        stackTrace,
      );
    }
  }

  static Future<void> _ensureSeeded(
    LocalStore store,
    Duration stageTimeout,
  ) async {
    try {
      await store.ensureSeeded().timeout(
        stageTimeout,
        onTimeout: () => throw TimeoutException(
          'Preparing local data (seeding) took too long. '
          'Your data has not been changed.',
          stageTimeout,
        ),
      );
    } catch (error, stackTrace) {
      if (error is TimeoutException) rethrow;
      Error.throwWithStackTrace(
        StateError('Initializing local Hive data failed: $error'),
        stackTrace,
      );
    }
  }

  static const List<String> _boxNames = [
    boxCustomers,
    boxSubscriptions,
    boxTransactions,
    boxCategories,
    boxPlans,
    boxMeta,
    boxSmsState,
    boxSmsRules,
    boxBudgets,
    boxRecurring,
    boxQuick,
  ];

  static Future<LocalStore> _openAllBoxes({
    StartupStageReporter? onStage,
    Duration stageTimeout = defaultStageTimeout,
  }) async {
    // Sequential, not Future.wait: one box at a time keeps the stage
    // report truthful (the named box is the one being waited on),
    // avoids eleven concurrent file-lock acquisitions, and the
    // event-loop yield between boxes lets timers and the loading
    // screen's elapsed counter run even if a box open is slow.
    final boxes = <Box>[];
    for (final name in _boxNames) {
      onStage?.call('box:$name');
      await Future<void>.delayed(Duration.zero);
      boxes.add(await _openBox(name, stageTimeout));
    }
    final store = LocalStore._(
      customers: boxes[0],
      subscriptions: boxes[1],
      transactions: boxes[2],
      categories: boxes[3],
      plans: boxes[4],
      meta: boxes[5],
      smsState: boxes[6],
      smsRules: boxes[7],
      budgets: boxes[8],
      recurring: boxes[9],
      quickExpenses: boxes[10],
    );
    // Roll back a restore/wipe that was killed half-way, before seeding
    // could paper over the half-empty boxes with defaults.
    try {
      await store.recoverInterruptedOperation().timeout(stageTimeout);
    } catch (_) {
      // Recovery is best effort; the safety copy stays for a later try.
    }
    onStage?.call('seeding');
    await Future<void>.delayed(Duration.zero);
    await _ensureSeeded(store, stageTimeout);
    return store;
  }

  /// Open storage boxes on mobile or web.
  static Future<LocalStore> open({
    StartupStageReporter? onStage,
    Duration stageTimeout = defaultStageTimeout,
  }) async {
    // Split the path lookup out of initFlutter so a wedged
    // path_provider platform call names itself instead of hiding
    // inside 'hive-init'. The plugin caches the directory, so the
    // lookup inside initFlutter below is then instant; the boxes
    // still live in exactly the same place (documents/vpn_ledger).
    onStage?.call('path-lookup');
    await Future<void>.delayed(Duration.zero);
    await getApplicationDocumentsDirectory().timeout(
      stageTimeout,
      onTimeout: () => throw TimeoutException(
        'Finding the local database folder (path-lookup) took too '
        'long. Your data has not been changed.',
        stageTimeout,
      ),
    );
    onStage?.call('hive-init');
    await Future<void>.delayed(Duration.zero);
    await Hive.initFlutter('vpn_ledger').timeout(
      stageTimeout,
      onTimeout: () => throw TimeoutException(
        'Finding the local database (hive-init) took too long. '
        'Your data has not been changed.',
        stageTimeout,
      ),
    );
    return _openAllBoxes(onStage: onStage, stageTimeout: stageTimeout);
  }

  /// Open storage boxes at a specific path (for tests).
  static Future<LocalStore> openAt(
    String path, {
    StartupStageReporter? onStage,
    Duration stageTimeout = defaultStageTimeout,
  }) async {
    onStage?.call('hive-init');
    Hive.init(path);
    return _openAllBoxes(onStage: onStage, stageTimeout: stageTimeout);
  }

  /// Seed default categories, plans, settings, and quick buttons.
  Future<void> ensureSeeded() async {
    if (categories.isEmpty) {
      for (final c in defaultCategories()) {
        await categories.put(c.id, c.toMap());
      }
    }
    if (plans.isEmpty) {
      for (final p in defaultPlans()) {
        await plans.put(p.id, p.toMap());
      }
    }
    if (quickExpenses.isEmpty) {
      for (final q in QuickExpense.defaults()) {
        await quickExpenses.put(q.id, q.toMap());
      }
    }
    // Migration: add personal categories to existing databases.
    await _seedPersonalCategoriesOnce();
    if (!meta.containsKey('settings')) {
      await meta.put('settings', const AppSettings().toMap());
    }
    if (!meta.containsKey('createdAt')) {
      await meta.put('createdAt', DateTime.now().millisecondsSinceEpoch);
    }
    await _migrateDataSchema();
  }

  // ---------- Data schema migrations ----------
  /// Version of the meaning of stored data (not of the backup file
  /// format). Bumped whenever the interpretation of existing rows
  /// changes, with a migration step below.
  ///
  /// * 1 — original data.
  /// * 2 — cash refunds (`credit == false`) no longer reduce a contact's
  ///   balance (commit 604fae4); legacy refunds are listed for the user
  ///   to review, never rewritten by guessing (see
  ///   [_migrateLegacyRefunds]).
  static const int currentDataSchema = 2;
  static const _dataSchemaKey = 'dataSchema';
  static const legacyRefundReviewKey = 'legacyRefundReviewIds';

  /// Refunds created before the semantics change shipped were recorded
  /// when every refund reduced the balance.
  static final DateTime legacyRefundCutoff = DateTime.utc(2026, 10, 7, 6, 27);

  int get dataSchema => (meta.get(_dataSchemaKey) as num?)?.toInt() ?? 1;

  Future<void> _migrateDataSchema() async {
    if (dataSchema >= currentDataSchema) return;
    if (dataSchema < 2) await _migrateLegacyRefunds();
    await meta.put(_dataSchemaKey, currentDataSchema);
  }

  /// Ids of legacy refunds the migration could not classify safely; the
  /// user should review them (they are left exactly as recorded).
  List<String> loadLegacyRefundReviewIds() {
    final raw = meta.get(legacyRefundReviewKey);
    if (raw is! List) return const [];
    return [for (final e in raw) if (e is String) e];
  }

  Future<void> clearLegacyRefundReview(String txnId) async {
    final current = loadLegacyRefundReviewIds();
    if (!current.contains(txnId)) return;
    await meta.put(
      legacyRefundReviewKey,
      current.where((e) => e != txnId).toList(),
    );
  }

  /// Schema 1 → 2. Under the old rules a cash refund also reduced the
  /// contact's balance, so users cancelled unpaid debt with it. Under the
  /// new rules such a row leaves the debt in place *and* counts as cash
  /// out. Which of the two a given legacy refund really was cannot be
  /// known from the data: a refund fully covered by the outstanding debt
  /// may still have been cash handed back (the customer had paid part of
  /// a larger debt, say), and flipping it to a debt cancellation would
  /// silently erase a cash outflow from a closed month and change that
  /// month's profit. So the migration rewrites **nothing** — every
  /// legacy refund keeps its exact date, amount and cash/credit flag —
  /// and only records their ids for review. The user decides each one
  /// (Settings lists them; opening and saving the row clears it), which
  /// is the only evidence that can settle the question.
  Future<void> _migrateLegacyRefunds() async {
    final legacy = loadTxns().where(
      (t) =>
          t.scope != TxnScope.personal &&
          t.customerId != null &&
          t.kind == TxnKind.refund &&
          !t.credit &&
          t.createdAt.toUtc().isBefore(legacyRefundCutoff),
    );
    if (legacy.isEmpty) return;
    final review = <String>[...loadLegacyRefundReviewIds()];
    for (final t in legacy) {
      if (!review.contains(t.id)) review.add(t.id);
    }
    await meta.put(legacyRefundReviewKey, review);
  }

  static List<Category> defaultCategories() {
    final income = [
      'Subscription sales',
      'Single-user configuration sales',
      'Subscription renewals',
      'Support and setup',
      'Account and license sales',
    ];
    final expense = [
      'Server / VPS purchase',
      'Domain and SSL',
      'Control panel and license',
      'Advertising and marketing',
      'Payment gateway fees',
      'Internet and work tools',
      'Salaries and wages',
      'Other expenses',
    ];
    final out = <Category>[];
    var i = 0;
    for (final name in income) {
      out.add(
        Category(id: newId(), name: name, kind: TxnKind.income, sortOrder: i++),
      );
    }
    i = 0;
    for (final name in expense) {
      out.add(
        Category(
          id: newId(),
          name: name,
          kind: TxnKind.expense,
          sortOrder: i++,
        ),
      );
    }
    return out;
  }

  /// Categories for personal finance.
  static List<Category> personalCategories() {
    const expense = <String>[
      'Food and dining',
      'Transport and fuel',
      'Housing and rent',
      'Utilities (water, electricity, gas)',
      'Internet and mobile top-up',
      'Health and medical',
      'Education',
      'Leisure and entertainment',
      'Personal shopping and clothing',
      'Gifts and occasions',
      'Sports and gym',
      'Travel and trips',
      'Other personal expenses',
    ];
    const income = <String>[
      'Salary',
      'Freelance income',
      'Investment returns',
      'Gifts and support',
      'Refunds and reimbursements',
      'Other personal income',
    ];
    final out = <Category>[];
    var i = 0;
    for (final name in income) {
      out.add(
        Category(
          id: newId(),
          name: name,
          kind: TxnKind.income,
          sortOrder: i++,
          scope: TxnScope.personal,
        ),
      );
    }
    i = 0;
    for (final name in expense) {
      out.add(
        Category(
          id: newId(),
          name: name,
          kind: TxnKind.expense,
          sortOrder: i++,
          scope: TxnScope.personal,
        ),
      );
    }
    return out;
  }

  /// Default subcategories under personal categories so common items like
  /// "Fuel" under "Transport and fuel" work out of the box and can be
  /// pinned as 1-tap shortcuts.
  static const Map<String, List<(String, bool)>> _personalSubcategories = {
    'Transport and fuel': [
      ('Fuel', true),
      ('Taxi and ride-share', false),
      ('Car maintenance', false),
    ],
    'Food and dining': [
      ('Restaurant and fast food', false),
      ('Cafe and snacks', false),
      ('Groceries and bakery', false),
    ],
    'Utilities (water, electricity, gas)': [
      ('Electricity bill', false),
      ('Water bill', false),
      ('Gas bill', false),
    ],
    'Housing and rent': [('Rent', false), ('Building charge', false)],
  };

  /// Add personal categories (and their default subcategories) to an
  /// existing database once.
  Future<void> _seedPersonalCategoriesOnce() async {
    if (meta.get('personalCategoriesSeeded') != true) {
      final existing = loadCategories().map((c) => c.name).toSet();
      for (final c in personalCategories()) {
        if (existing.contains(c.name)) continue;
        await categories.put(c.id, c.toMap());
      }
      await meta.put('personalCategoriesSeeded', true);
    }
    if (meta.get('personalSubcategoriesSeeded') != true) {
      final loaded = loadCategories();
      final existingNames = loaded.map((c) => c.name).toSet();
      var order = loaded.isEmpty
          ? 0
          : loaded.map((c) => c.sortOrder).reduce((a, b) => a > b ? a : b) + 1;
      for (final entry in _personalSubcategories.entries) {
        final parent = loaded
            .where((c) => c.name == entry.key && c.parentId == null)
            .firstOrNull;
        if (parent == null) continue;
        for (final (subName, shortcut) in entry.value) {
          if (existingNames.contains(subName)) continue;
          final sub = Category(
            id: newId(),
            name: subName,
            kind: parent.kind,
            sortOrder: order++,
            scope: parent.scope,
            parentId: parent.id,
            isShortcut: shortcut,
          );
          await categories.put(sub.id, sub.toMap());
          existingNames.add(subName);
        }
      }
      await meta.put('personalSubcategoriesSeeded', true);
    }
  }

  /// Default sales plans.
  static List<Plan> defaultPlans() => [
    Plan(id: newId(), name: '1 month, 50 GB', price: 250000, dataLimitGb: 50),
    Plan(id: newId(), name: '1 month, unlimited', price: 350000),
    Plan(
      id: newId(),
      name: '3 months, unlimited',
      price: 900000,
      durationValue: 3,
    ),
  ];

  // ---------- Read ----------
  /// Decode every record of [box] independently. A record that cannot
  /// be decoded (a null or string date, a non-map value) is skipped and
  /// remembered in [quarantined] instead of failing the whole box: one
  /// bad row used to make startup fail, leaving the user no way into the
  /// app to export or fix anything.
  List<T> _decodeBox<T>(Box box, T Function(Map<String, dynamic>) fromMap) {
    _quarantine.removeWhere((key, _) => key.startsWith('${box.name}/'));
    final out = <T>[];
    for (final key in box.keys) {
      final raw = box.get(key);
      try {
        if (raw is! Map) throw const FormatException('not a record');
        out.add(fromMap(Map<String, dynamic>.from(raw)));
      } catch (error) {
        _quarantine['${box.name}/$key'] = QuarantinedRecord(
          box: box.name,
          key: '$key',
          error: '$error',
          raw: raw,
        );
      }
    }
    return out;
  }

  static Txn _decodeTxn(Map<String, dynamic> m) {
    // Txn.fromMap defaults a missing amount to 0; on disk that is a
    // broken row, not a free transaction.
    if (m['amount'] is! num) throw const FormatException('amount');
    return Txn.fromMap(m);
  }

  List<Customer> loadCustomers() => _decodeBox(customers, Customer.fromMap);

  List<Subscription> loadSubscriptions() =>
      _decodeBox(subscriptions, Subscription.fromMap);

  List<Txn> loadTxns() => _decodeBox(transactions, _decodeTxn);

  List<Category> loadCategories() =>
      _decodeBox(categories, Category.fromMap)
        ..sort((a, b) {
          final k = a.kind.index.compareTo(b.kind.index);
          return k != 0 ? k : a.sortOrder.compareTo(b.sortOrder);
        });

  List<Plan> loadPlans() =>
      _decodeBox(plans, Plan.fromMap)..sort((a, b) => a.name.compareTo(b.name));

  AppSettings loadSettings() {
    final raw = meta.get('settings');
    if (raw is Map) return AppSettings.fromMap(Map<String, dynamic>.from(raw));
    return const AppSettings();
  }

  // ---------- Write ----------
  Future<void> putCustomer(Customer c) => customers.put(c.id, c.toMap());
  Future<void> deleteCustomer(String id) => customers.delete(id);

  Future<void> putSubscription(Subscription s) =>
      subscriptions.put(s.id, s.toMap());
  Future<void> deleteSubscription(String id) => subscriptions.delete(id);

  Future<void> putTxn(Txn t) => transactions.put(t.id, t.toMap());
  Future<void> deleteTxn(String id) => transactions.delete(id);

  Future<void> putCategory(Category c) => categories.put(c.id, c.toMap());
  Future<void> deleteCategory(String id) => categories.delete(id);

  Future<void> putPlan(Plan p) => plans.put(p.id, p.toMap());
  Future<void> deletePlan(String id) => plans.delete(id);

  Future<void> saveSettings(AppSettings s) => meta.put('settings', s.toMap());

  /// Erase the ledger (wipe, or before loading demo data).
  ///
  /// A persistent safety copy of every box is written first, and an
  /// in-progress marker is kept until the wipe has finished, so a wipe
  /// killed half-way is rolled back on the next start. The copy guards
  /// the operation itself only: once the wipe has succeeded it is
  /// deleted, so "erase all data" really erases — a full copy of the
  /// erased ledger must not linger on the phone invisibly and forever.
  /// (A restore keeps its copy instead, as an undo the user can see and
  /// delete in Settings; see [safetyCopyInfo].)
  ///
  /// The app lock (PIN hash, biometrics, wrong-PIN throttle) and the
  /// device notification sound belong to this phone and survive: wiping
  /// the data used to switch the lock off silently.
  Future<void> clearAll({String reason = 'wipe'}) async {
    final local = loadSettings();
    final pinAttempts = pinAttemptState();
    await writeSafetyCopy(reason, inProgress: true);
    for (final box in _allBoxes) {
      await box.clear();
    }
    await ensureSeeded();
    await saveSettings(
      loadSettings().copyWith(
        pinHash: local.pinHash,
        clearPin: local.pinHash == null,
        biometricUnlock: local.biometricUnlock,
        notificationSoundUri: local.notificationSoundUri,
        notificationSoundName: local.notificationSoundName,
      ),
    );
    await _savePinAttemptState(pinAttempts);
    // Success: the guard copy goes with the data it guarded. If this
    // delete fails the error propagates rather than leaving a full
    // copy of the erased ledger behind silently.
    await _finishSafeOperation(deleteCopy: true);
  }

  List<Box> get _allBoxes => [
    customers,
    subscriptions,
    transactions,
    categories,
    plans,
    meta,
    smsState,
    smsRules,
    budgets,
    recurring,
    quickExpenses,
  ];

  // ---------- Persistent safety copy ----------
  /// Separate box, never cleared by a wipe or restore. Opened only when
  /// needed and closed again right away, so it never lingers between
  /// stores (Hive keys open boxes by name, not by path).
  static const boxSafety = 'safety_copy';
  static const _safetyCopyKey = 'copy';
  static const _safetyInProgressKey = 'inProgress';

  Future<T> _withSafetyBox<T>(Future<T> Function(Box box) body) async {
    final box = await Hive.openBox(boxSafety);
    try {
      return await body(box);
    } finally {
      await box.close();
    }
  }

  /// Persist a full copy of every box (taken before a restore, a wipe or
  /// a demo load). With [inProgress] an operation marker is set as well;
  /// it is cleared by [_finishSafeOperation]. If the app dies in between,
  /// [recoverInterruptedOperation] rolls back to this copy on next start.
  Future<void> writeSafetyCopy(String reason, {bool inProgress = false}) {
    final copy = <String, dynamic>{
      'reason': reason,
      'at': DateTime.now().millisecondsSinceEpoch,
      'boxes': <String, dynamic>{
        for (final box in _allBoxes)
          box.name: <dynamic, dynamic>{
            for (final entry in box.toMap().entries)
              entry.key: _deepCopy(entry.value),
          },
      },
    };
    return _withSafetyBox((box) async {
      await box.put(_safetyCopyKey, copy);
      if (inProgress) {
        await box.put(_safetyInProgressKey, {
          'reason': reason,
          'at': copy['at'],
        });
      }
      await box.flush();
    });
  }

  /// Clear the in-progress marker. With [deleteCopy] the copy itself is
  /// deleted too (a finished wipe/demo load — see [clearAll]); without
  /// it the copy stays as the visible, deletable undo of a restore.
  Future<void> _finishSafeOperation({bool deleteCopy = false}) =>
      _withSafetyBox((box) async {
        await box.delete(_safetyInProgressKey);
        if (deleteCopy) await box.delete(_safetyCopyKey);
        await box.flush();
      });

  /// Delete the safety copy (the pre-restore undo shown in Settings).
  /// The in-progress marker is left alone: it only exists while an
  /// operation is running, and deleting it here would disarm the
  /// interrupted-operation rollback.
  Future<void> deleteSafetyCopy() async {
    if (!await Hive.boxExists(boxSafety)) return;
    await _withSafetyBox((box) async {
      await box.delete(_safetyCopyKey);
      await box.flush();
    });
  }

  /// When and why the latest safety copy was taken, or null.
  Future<({String reason, DateTime at})?> safetyCopyInfo() async {
    if (!await Hive.boxExists(boxSafety)) return null;
    return _withSafetyBox((box) async {
      final raw = box.get(_safetyCopyKey);
      if (raw is! Map || raw['boxes'] is! Map) return null;
      return (
        reason: '${raw['reason'] ?? ''}',
        at: DateTime.fromMillisecondsSinceEpoch(
          (raw['at'] as num?)?.toInt() ?? 0,
        ),
      );
    });
  }

  /// Put every box back exactly as it was in the latest safety copy
  /// (undo the last restore, or roll back an interrupted operation).
  /// Returns false when there is no copy.
  Future<bool> restoreSafetyCopy() async {
    if (!await Hive.boxExists(boxSafety)) return false;
    final raw = await _withSafetyBox((box) async => box.get(_safetyCopyKey));
    if (raw is! Map || raw['boxes'] is! Map) return false;
    final saved = Map<dynamic, dynamic>.from(raw['boxes'] as Map);
    for (final box in _allBoxes) {
      final content = saved[box.name];
      if (content is! Map) continue;
      await box.clear();
      await box.putAll(Map<dynamic, dynamic>.from(content));
    }
    return true;
  }

  /// Called at open: if a restore/wipe/demo load was interrupted (its
  /// marker is still set), roll back to the copy taken before it. Once
  /// the rollback has landed the copy has done its job and is deleted
  /// with the marker, so it does not linger as an invisible duplicate
  /// of the ledger. (Dying mid-rollback keeps both, and the next start
  /// retries.)
  Future<void> recoverInterruptedOperation() async {
    if (!await Hive.boxExists(boxSafety)) return;
    final marker = await _withSafetyBox(
      (box) async => box.get(_safetyInProgressKey),
    );
    if (marker is! Map) return;
    final rolledBack = await restoreSafetyCopy();
    if (rolledBack) {
      recoveredInterruptedOperation = '${marker['reason'] ?? ''}';
    }
    await _finishSafeOperation(deleteCopy: rolledBack);
  }

  // ---------- Backups ----------
  /// All data as a Map (for JSON export).
  Map<String, dynamic> exportAll() => {
    'app': 'vpn_ledger',
    'schema': 1,
    'dataSchema': dataSchema,
    'exportedAt': DateTime.now().toIso8601String(),
    'settings': loadSettings().toMap(
      includeDeviceNotificationSound: false,
      includeAppLock: false,
    ),
    'customers': loadCustomers().map((e) => e.toMap()).toList(),
    'subscriptions': loadSubscriptions().map((e) => e.toMap()).toList(),
    'transactions': loadTxns().map((e) => e.toMap()).toList(),
    'categories': loadCategories().map((e) => e.toMap()).toList(),
    'plans': loadPlans().map((e) => e.toMap()).toList(),
    'smsRules': loadSmsRules().map((e) => e.toMap()).toList(),
    // The user's SMS-text retention choice (0 = keep forever). It is
    // a preference, not review state: carrying it in the backup is
    // what stops a restore from silently resetting "keep forever"
    // to a deleting default on the new phone. Optional on restore,
    // so older backups without it still import.
    'smsBodyRetentionDays': smsBodyRetentionDays(),
    'budgets': loadBudgets().map((e) => e.toMap()).toList(),
    'recurring': loadRecurring().map((e) => e.toMap()).toList(),
    'quickExpenses': loadQuickExpenses().map((e) => e.toMap()).toList(),
    // Records that could not be decoded are carried verbatim so an
    // export never silently drops data. Restore cannot load them back
    // (that is why they are quarantined) but counts them in its report
    // instead of dropping them silently.
    if (_quarantine.isNotEmpty)
      'quarantined': [
        for (final q in _quarantine.values)
          {
            'box': q.box,
            'key': q.key,
            'error': q.error,
            'raw': _jsonSafe(q.raw),
          },
      ],
  };

  static Object? _jsonSafe(Object? value) {
    if (value == null || value is num || value is String || value is bool) {
      if (value is double && !value.isFinite) return '$value';
      return value;
    }
    if (value is Map) {
      return {
        for (final e in value.entries) '${e.key}': _jsonSafe(e.value),
      };
    }
    if (value is List) return value.map(_jsonSafe).toList();
    return '$value';
  }

  /// Restore from a backup file, atomically as far as Hive allows.
  ///
  /// Three lines of defence, in order:
  ///
  /// 1. **Validate everything before touching disk.** Required top-level
  ///    keys must be present (a truncated or foreign file that merely
  ///    claims `app: vpn_ledger` must not wipe the ledger to empty),
  ///    every record must carry its essential fields with sane types,
  ///    amounts/rates must be finite and non-negative (rates positive),
  ///    currencies must exist in the restored settings, dates must be
  ///    plausible, enum names must be known, and every cross-reference
  ///    (subscription→customer/plan, transaction→customer/category/
  ///    subscription, budget/recurring/quick→category/customer,
  ///    category→parent) must resolve inside the file.
  /// 2. **Snapshot, then replace.** The current boxes are deep-copied in
  ///    memory first; if any write fails halfway, the snapshot is put
  ///    back so the ledger is never left half-erased. (Hive has no
  ///    multi-box transaction, so this rollback is the atomicity
  ///    boundary; a process kill mid-write can still interrupt it.)
  /// 3. **Device-local state survives.** The app lock (PIN hash,
  ///    biometrics, failed-attempt throttle) and the SMS review state
  ///    belong to this phone, not the backup: restoring must neither
  ///    unlock the phone nor resurrect already-reviewed bank SMS as
  ///    fresh suggestions that could be recorded twice. The SMS-text
  ///    retention choice is the exception that travels with the
  ///    backup when the file carries it (older files preserve the
  ///    local choice), so a restore never silently re-enables
  ///    irreversible text deletion. The in-memory
  ///    review *queue* is cleared by the repository instead, since its
  ///    entries were parsed against the pre-restore rules/customers.
  ///
  /// Compatibility: backups from before budgets/recurring/quick-expenses/
  /// SMS-rules existed lack those keys and still restore (treated as
  /// empty), and a missing `schema` means schema 1. Everything the
  /// current exporter writes is required, so a current backup that lost
  /// a section in transit is rejected rather than silently emptied.
  Future<RestoreReport> importAll(Map<String, dynamic> data) async {
    final repairs = <String, int>{};
    void repaired(String what) => repairs[what] = (repairs[what] ?? 0) + 1;
    // Undecodable records the exporter carried verbatim (see
    // [exportAll]) cannot be loaded back; count them so the restore
    // report tells the user they were not restored.
    final quarantinedInFile = data['quarantined'];
    if (quarantinedInFile is List) {
      for (var i = 0; i < quarantinedInFile.length; i++) {
        repaired('Unreadable records in the file were not restored');
      }
    }
    if (data['app'] != 'vpn_ledger') {
      throw const FormatException('This file is not a Poolland backup.');
    }
    final schemaRaw = data['schema'];
    if (schemaRaw != null && schemaRaw is! num) {
      throw const FormatException('Invalid backup schema.');
    }
    final schema = (schemaRaw as num?)?.toInt() ?? 1;
    if (schema != 1) {
      throw FormatException('Unsupported backup schema: $schema.');
    }
    // Meaning-of-data version (see [currentDataSchema]). Missing means
    // the file predates it, so the restored rows are migrated.
    final dataSchemaRaw = data['dataSchema'];
    if (dataSchemaRaw != null && dataSchemaRaw is! num) {
      throw const FormatException('Invalid backup data schema.');
    }
    final fileDataSchema = (dataSchemaRaw as num?)?.toInt() ?? 1;
    if (fileDataSchema > currentDataSchema) {
      throw const FormatException(
        'This backup was made by a newer version of the app.',
      );
    }

    const requiredKeys = [
      'settings',
      'customers',
      'subscriptions',
      'transactions',
      'categories',
      'plans',
    ];
    for (final key in requiredKeys) {
      if (!data.containsKey(key) || data[key] == null) {
        throw FormatException('Backup is missing "$key" data.');
      }
    }

    List<Map<String, dynamic>> parseRecords(
      String key, {
      bool required = true,
    }) {
      final rawList = data[key];
      if (rawList == null) {
        if (required) {
          throw FormatException('Backup is missing "$key" data.');
        }
        return <Map<String, dynamic>>[];
      }
      if (rawList is! List) throw FormatException('Invalid "$key" data.');
      final records = <Map<String, dynamic>>[];
      final ids = <String>{};
      for (var i = 0; i < rawList.length; i++) {
        final raw = rawList[i];
        if (raw is! Map) {
          throw FormatException('Invalid "$key" record at index $i.');
        }
        final record = Map<String, dynamic>.from(raw);
        final id = record['id'];
        if (id is! String || id.trim().isEmpty || !ids.add(id)) {
          throw FormatException(
            'Missing or duplicate ID in "$key" at index $i.',
          );
        }
        records.add(record);
      }
      return records;
    }

    List<T> decode<T>(
      String key,
      T Function(Map<String, dynamic>) fromMap, {
      bool required = true,
      void Function(Map<String, dynamic> record)? validateRaw,
    }) {
      final out = <T>[];
      for (final record in parseRecords(key, required: required)) {
        try {
          validateRaw?.call(record);
          out.add(fromMap(record));
        } on FormatException {
          rethrow;
        } catch (error) {
          throw FormatException('Invalid "$key" record: $error');
        }
      }
      return out;
    }

    // ---- Raw field validators (the fromMap factories default silently,
    // which is right for on-disk legacy data and wrong for a file that
    // is about to replace the whole ledger). ----
    void requireKeys(
      Map<String, dynamic> record,
      String key,
      List<String> fields,
    ) {
      for (final field in fields) {
        if (!record.containsKey(field)) {
          throw FormatException('A "$key" record is missing "$field".');
        }
      }
    }

    void checkAmount(Object? value, String what, {bool positive = false}) {
      if (value == null) return;
      if (value is! num || !value.isFinite) {
        throw FormatException('Invalid $what in backup.');
      }
      if (positive ? value <= 0 : value < 0) {
        throw FormatException('Invalid $what in backup.');
      }
    }

    void checkDate(Object? value, String what, {bool required = false}) {
      if (value == null) {
        if (required) throw FormatException('Missing $what in backup.');
        return;
      }
      // Epoch millis between 1900 and 2100. Anything else is corruption
      // (or seconds/microseconds in a millis field), not a real date.
      // Dates before 1970 are legitimate: the date pickers allow them,
      // and rejecting them made the app's own backups unrestorable.
      if (value is! num ||
          !value.isFinite ||
          value < minBackupDateMs ||
          value > maxBackupDateMs) {
        throw FormatException('Invalid $what in backup.');
      }
    }

    void checkEnum(Object? value, String what, List<String> allowed) {
      if (value == null) return;
      if (value is! String || !allowed.contains(value)) {
        throw FormatException('Invalid $what in backup.');
      }
    }

    void checkRef(Object? value, String what) {
      if (value == null) return;
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('Invalid $what reference in backup.');
      }
    }

    // The app lock stays with the phone. Otherwise an old backup would
    // quietly switch the lock off, and a backup from a phone whose PIN
    // was forgotten would lock the user out.
    final localSettings = loadSettings();
    final localPinHash = localSettings.pinHash;
    final localBiometricUnlock = localSettings.biometricUnlock;
    final localPinAttempts = pinAttemptState();
    final localSoundUri = localSettings.notificationSoundUri;
    final localSoundName = localSettings.notificationSoundName;
    final localCreatedAt = meta.get('createdAt');
    // Like the SMS anti-duplicate state, recorded link-event ids
    // survive a restore: the sales they deduplicate may be in the
    // backup, and re-queueing them would invite recording them twice.
    final localRecordSalesConsumed = loadRecordSalesConsumedIds();
    // The local SMS-text retention choice, for backups taken before
    // the choice was carried in the file: restoring one must not
    // reset "keep forever" (or any explicit choice) to a default.
    final localSmsBodyRetention = meta.get(_smsBodyRetentionKey);
    // A backup that carries the choice wins over the local one —
    // that is the point of carrying it. Validate before touching
    // disk, like everything else in the file.
    final retentionRaw = data['smsBodyRetentionDays'];
    int? restoredSmsBodyRetention;
    if (retentionRaw != null) {
      if (retentionRaw is! num ||
          !retentionRaw.isFinite ||
          retentionRaw < 0 ||
          retentionRaw > 36500 ||
          retentionRaw != retentionRaw.roundToDouble()) {
        throw const FormatException(
          'Invalid SMS retention days in backup.',
        );
      }
      restoredSmsBodyRetention = retentionRaw.toInt();
    }

    final settingsRaw = data['settings'];
    if (settingsRaw is! Map) {
      throw const FormatException('Invalid settings data.');
    }
    final settingsMap = Map<String, dynamic>.from(settingsRaw);
    final AppSettings restoredSettings;
    try {
      restoredSettings = AppSettings.fromMap(settingsMap);
    } catch (error) {
      throw FormatException('Invalid settings data: $error');
    }
    _validateRestoredSettings(settingsMap, restoredSettings);
    final currencyCodes = restoredSettings.currencies
        .map((c) => c.code)
        .toSet();
    // Currencies used by records but missing from the settings table
    // (removed after an SMS import booked one, say). Repaired below by
    // re-adding a definition, with the latest snapshot rate seen on a
    // transaction as the hint.
    final missingCurrencies = <String>{};
    final rateHints = <String, ({num rate, num date})>{};

    void checkCurrency(Object? value, String what) {
      if (value == null) return;
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('A $what has an invalid currency code.');
      }
      if (!currencyCodes.contains(value)) missingCurrencies.add(value);
    }

    final restoredCustomers = decode(
      'customers',
      Customer.fromMap,
      validateRaw: (r) {
        requireKeys(r, 'customers', ['name', 'createdAt']);
        if (r['name'] is! String || (r['name'] as String).trim().isEmpty) {
          // A nameless contact cannot be listed (the avatar is built
          // from the first character); the entry form refuses one, so a
          // file carrying one never came from the app.
          throw const FormatException('A customer record has no name.');
        }
        checkDate(r['createdAt'], 'customer creation date', required: true);
        final opening = r['openingBalance'];
        if (opening != null && (opening is! num || !opening.isFinite)) {
          throw const FormatException(
            'Invalid customer opening balance in backup.',
          );
        }
      },
    );
    final restoredPlans = decode(
      'plans',
      Plan.fromMap,
      validateRaw: (r) {
        requireKeys(r, 'plans', ['name']);
        if (r['name'] is! String || (r['name'] as String).trim().isEmpty) {
          throw const FormatException('A plan record has no name.');
        }
        checkAmount(r['price'], 'plan price');
        checkAmount(r['dataLimitGb'], 'plan data volume', positive: true);
        checkCurrency(r['currency'], 'plan');
        checkEnum(r['durationUnit'], 'plan duration unit', [
          for (final u in PlanDurationUnit.values) u.name,
        ]);
        final duration = r['durationValue'];
        if (duration != null &&
            (duration is! num || duration < 1 || duration > 1200)) {
          throw const FormatException('Invalid plan duration in backup.');
        }
      },
    );
    final restoredCategories = decode(
      'categories',
      Category.fromMap,
      validateRaw: (r) {
        requireKeys(r, 'categories', ['name', 'kind']);
        if (r['name'] is! String || (r['name'] as String).trim().isEmpty) {
          throw const FormatException('A category record has no name.');
        }
        checkEnum(r['kind'], 'category kind', [
          TxnKind.income.name,
          TxnKind.expense.name,
        ]);
        checkEnum(r['scope'], 'category scope', [
          for (final s in TxnScope.values) s.name,
        ]);
        checkRef(r['parentId'], 'category parent');
      },
    );
    final restoredSubscriptions = decode(
      'subscriptions',
      Subscription.fromMap,
      validateRaw: (r) {
        requireKeys(r, 'subscriptions', ['customerId', 'startDate', 'endDate']);
        checkRef(r['customerId'], 'subscription customer');
        checkRef(r['planId'], 'subscription plan');
        checkDate(r['startDate'], 'subscription start date', required: true);
        checkDate(r['endDate'], 'subscription end date', required: true);
        checkDate(r['createdAt'], 'subscription creation date');
        if ((r['endDate'] as num) < (r['startDate'] as num)) {
          throw const FormatException(
            'A subscription ends before it starts in the backup.',
          );
        }
        checkAmount(r['amount'], 'subscription amount');
        checkAmount(
          r['dataLimitGb'],
          'subscription data volume',
          positive: true,
        );
        checkAmount(r['usedGb'], 'subscription used volume');
        if (r['usedGb'] != null && r['dataLimitGb'] == null) {
          throw const FormatException(
            'A subscription records used volume without a total volume.',
          );
        }
        checkDate(r['volumeUpdatedAt'], 'subscription volume update date');
        checkCurrency(r['currency'], 'subscription');
        final devices = r['deviceCount'];
        if (devices != null &&
            (devices is! num || devices < 1 || devices > 10000)) {
          throw const FormatException(
            'Invalid subscription device count in backup.',
          );
        }
      },
    );
    final restoredTransactions = decode(
      'transactions',
      Txn.fromMap,
      validateRaw: (r) {
        requireKeys(r, 'transactions', ['kind', 'amount', 'date']);
        checkEnum(r['kind'], 'transaction kind', [
          for (final k in TxnKind.values) k.name,
        ]);
        checkEnum(r['scope'], 'transaction scope', [
          for (final s in TxnScope.values) s.name,
        ]);
        checkAmount(r['amount'], 'transaction amount', positive: true);
        checkAmount(
          r['rateToBase'],
          'transaction exchange rate',
          positive: true,
        );
        checkCurrency(r['currency'], 'transaction');
        checkDate(r['date'], 'transaction date', required: true);
        final code = r['currency'];
        final rate = r['rateToBase'];
        if (code is String && rate is num && !currencyCodes.contains(code)) {
          final hint = rateHints[code];
          final date = r['date'] as num;
          if (hint == null || date > hint.date) {
            rateHints[code] = (rate: rate, date: date);
          }
        }
        checkDate(r['createdAt'], 'transaction creation date');
        checkRef(r['categoryId'], 'transaction category');
        checkRef(r['customerId'], 'transaction customer');
        checkRef(r['subscriptionId'], 'transaction subscription');
      },
    );
    final restoredSmsRules = decode(
      'smsRules',
      BankRule.fromMap,
      required: false,
      validateRaw: (r) {
        requireKeys(r, 'smsRules', ['bankName']);
        checkEnum(r['defaultUnit'], 'SMS rule amount unit', [
          for (final u in AmountUnit.values) u.name,
        ]);
      },
    );
    final restoredBudgets = decode(
      'budgets',
      Budget.fromMap,
      required: false,
      validateRaw: (r) {
        requireKeys(r, 'budgets', ['categoryId', 'limit']);
        checkRef(r['categoryId'], 'budget category');
        checkAmount(r['limit'], 'budget limit');
        checkEnum(r['scope'], 'budget scope', [
          for (final s in TxnScope.values) s.name,
        ]);
      },
    );
    final restoredRecurring = decode(
      'recurring',
      RecurringRule.fromMap,
      required: false,
      validateRaw: (r) {
        requireKeys(r, 'recurring', ['title', 'amount', 'startDate']);
        // Recurring rules only ever post income/expense; anything else
        // (a balance adjustment above all) must not sneak in via a
        // crafted backup and post itself on schedule.
        checkEnum(r['kind'], 'recurring kind', [
          TxnKind.income.name,
          TxnKind.expense.name,
        ]);
        checkEnum(r['scope'], 'recurring scope', [
          for (final s in TxnScope.values) s.name,
        ]);
        checkEnum(r['period'], 'recurring period', [
          for (final p in RecurringPeriod.values) p.name,
        ]);
        checkAmount(r['amount'], 'recurring amount');
        checkCurrency(r['currency'], 'recurring rule');
        checkDate(r['startDate'], 'recurring start date', required: true);
        checkDate(r['endDate'], 'recurring end date');
        checkDate(r['lastPosted'], 'recurring last-posted date');
        if (r['endDate'] is num &&
            (r['endDate'] as num) < (r['startDate'] as num)) {
          throw const FormatException(
            'A recurring rule ends before it starts in the backup.',
          );
        }
        final day = r['dayOfMonth'];
        if (day != null && (day is! num || day < 1 || day > 31)) {
          throw const FormatException(
            'Invalid recurring day of month in backup.',
          );
        }
        checkRef(r['categoryId'], 'recurring category');
        checkRef(r['customerId'], 'recurring customer');
      },
    );
    final restoredQuickExpenses = decode(
      'quickExpenses',
      QuickExpense.fromMap,
      required: false,
      validateRaw: (r) {
        requireKeys(r, 'quickExpenses', ['label']);
        checkEnum(r['kind'], 'quick-expense kind', [
          TxnKind.income.name,
          TxnKind.expense.name,
        ]);
        checkEnum(r['scope'], 'quick-expense scope', [
          for (final s in TxnScope.values) s.name,
        ]);
        // Zero is meaningful here ("ask for the amount when tapped").
        checkAmount(r['amount'], 'quick-expense amount');
        checkRef(r['categoryId'], 'quick-expense category');
      },
    );

    // ---- Currencies used by records must exist. ----
    var settingsToRestore = restoredSettings;
    for (final code in missingCurrencies) {
      final hint = rateHints[code]?.rate.toDouble();
      final known = AppSettings.defaultCurrencies
          .where((c) => c.code == code)
          .firstOrNull;
      // A snapshot rate of 1 on a non-base currency is the old bug's
      // fingerprint (an unknown code booked at Toman's rate), not a rate.
      final rate = (hint != null && hint > 0 && hint != 1)
          ? hint
          : known?.rateToBase;
      if (rate == null) {
        throw FormatException(
          'Currency $code is used in the backup but has no exchange rate.',
        );
      }
      settingsToRestore = settingsToRestore.copyWith(
        currencies: [
          ...settingsToRestore.currencies,
          (known ??
                  CurrencyDef(
                    code: code,
                    name: code,
                    symbol: code,
                    rateToBase: rate,
                    decimals: 2,
                  ))
              .copyWith(rateToBase: rate),
        ],
      );
      repaired('Missing currency re-added (check its rate)');
    }

    // ---- Cross-references. ----
    // A subscription without its customer is structural corruption and
    // rejects the file. Every other reference is optional: one that no
    // longer resolves is cleared (or, for a budget, the budget dropped)
    // and counted, the same outcome the app's own delete paths produce.
    final customerIds = restoredCustomers.map((e) => e.id).toSet();
    final planIds = restoredPlans.map((e) => e.id).toSet();
    final categoryById = {for (final c in restoredCategories) c.id: c};

    void requireRef(bool ok, String message) {
      if (!ok) throw FormatException(message);
    }

    for (var i = 0; i < restoredSubscriptions.length; i++) {
      final s = restoredSubscriptions[i];
      requireRef(
        customerIds.contains(s.customerId),
        'A subscription references a missing customer.',
      );
      if (s.planId != null && !planIds.contains(s.planId)) {
        restoredSubscriptions[i] = Subscription.fromMap({
          ...s.toMap(),
          'planId': null,
        });
        repaired('Subscription unlinked from a missing plan');
      }
    }
    final subscriptionIds = restoredSubscriptions.map((e) => e.id).toSet();
    for (var i = 0; i < restoredCategories.length; i++) {
      final c = restoredCategories[i];
      if (c.parentId == null) continue;
      final parent = categoryById[c.parentId];
      final valid =
          parent != null &&
          parent.parentId == null &&
          parent.id != c.id &&
          parent.kind == c.kind &&
          parent.scope == c.scope;
      if (!valid) {
        restoredCategories[i] = c.copyWith(clearParentId: true);
        repaired('Subcategory moved to the top level');
      }
    }
    for (var i = 0; i < restoredTransactions.length; i++) {
      final t = restoredTransactions[i];
      final badCustomer =
          t.customerId != null && !customerIds.contains(t.customerId);
      final badCategory =
          t.categoryId != null && !categoryById.containsKey(t.categoryId);
      final badSubscription =
          t.subscriptionId != null &&
          !subscriptionIds.contains(t.subscriptionId);
      if (!badCustomer && !badCategory && !badSubscription) continue;
      restoredTransactions[i] = t.copyWith(
        clearCustomer: badCustomer,
        clearCategory: badCategory,
        clearSubscription: badSubscription,
      );
      if (badCustomer) repaired('Transaction unlinked from a missing contact');
      if (badCategory) {
        repaired('Transaction unlinked from a missing category');
      }
      if (badSubscription) {
        repaired('Transaction unlinked from a missing subscription');
      }
    }
    final budgetCount = restoredBudgets.length;
    restoredBudgets.removeWhere(
      (b) => !categoryById.containsKey(b.categoryId),
    );
    for (var i = restoredBudgets.length; i < budgetCount; i++) {
      repaired('Budget on a missing category removed');
    }
    for (var i = 0; i < restoredRecurring.length; i++) {
      final r = restoredRecurring[i];
      final badCategory =
          r.categoryId != null && !categoryById.containsKey(r.categoryId);
      final badCustomer =
          r.customerId != null && !customerIds.contains(r.customerId);
      if (!badCategory && !badCustomer) continue;
      restoredRecurring[i] = r.copyWith(
        clearCategory: badCategory,
        clearCustomer: badCustomer,
      );
      if (badCategory) {
        repaired('Recurring rule unlinked from a missing category');
      }
      if (badCustomer) {
        repaired('Recurring rule unlinked from a missing contact');
      }
    }
    for (var i = 0; i < restoredQuickExpenses.length; i++) {
      final q = restoredQuickExpenses[i];
      if (q.categoryId == null || categoryById.containsKey(q.categoryId)) {
        continue;
      }
      restoredQuickExpenses[i] = q.copyWith(clearCategory: true);
      repaired('Quick button unlinked from a missing category');
    }

    // ---- Replace, with rollback to the pre-restore snapshot. ----
    // smsState is deliberately untouched (see the doc comment): the
    // anti-duplicate review state survives the restore.
    final boxes = <Box>[
      customers,
      subscriptions,
      transactions,
      categories,
      plans,
      meta,
      smsRules,
      budgets,
      recurring,
      quickExpenses,
    ];
    // Persistent copy first: the in-memory snapshot below handles a
    // failed write, this one survives the app being killed mid-restore
    // (rolled back on next start) and lets the user undo the restore.
    await writeSafetyCopy('restore', inProgress: true);
    final snapshot = <Box, Map<dynamic, dynamic>>{
      for (final box in boxes)
        box: {
          for (final entry in box.toMap().entries)
            entry.key: _deepCopy(entry.value),
        },
    };

    try {
      for (final box in boxes) {
        await box.clear();
      }
      await meta.putAll({
        'settings': settingsToRestore
            .copyWith(
              pinHash: localPinHash,
              clearPin: localPinHash == null,
              biometricUnlock: localBiometricUnlock,
              // The notification sound is a device-local file, excluded
              // from backups; keep this phone's choice.
              notificationSoundUri: localSoundUri,
              notificationSoundName: localSoundName,
            )
            .toMap(),
        'createdAt': ?localCreatedAt,
        _dataSchemaKey: fileDataSchema,
        if (localRecordSalesConsumed.isNotEmpty)
          _recordSalesConsumedKey: localRecordSalesConsumed,
        if (restoredSmsBodyRetention != null)
          _smsBodyRetentionKey: restoredSmsBodyRetention
        else if (localSmsBodyRetention != null)
          _smsBodyRetentionKey: localSmsBodyRetention,
        // The restored category set is authoritative: without these
        // flags ensureSeeded would resurrect personal categories the
        // user had deleted before taking the backup. An empty set is
        // the one case that should still seed defaults.
        if (restoredCategories.isNotEmpty) ...{
          'personalCategoriesSeeded': true,
          'personalSubcategoriesSeeded': true,
        },
      });
      await _savePinAttemptState(localPinAttempts);
      await customers.putAll({
        for (final v in restoredCustomers) v.id: v.toMap(),
      });
      await subscriptions.putAll({
        for (final v in restoredSubscriptions) v.id: v.toMap(),
      });
      await transactions.putAll({
        for (final v in restoredTransactions) v.id: v.toMap(),
      });
      await categories.putAll({
        for (final v in restoredCategories) v.id: v.toMap(),
      });
      await plans.putAll({for (final v in restoredPlans) v.id: v.toMap()});
      await smsRules.putAll({
        for (final v in restoredSmsRules) v.id: v.toMap(),
      });
      await budgets.putAll({for (final v in restoredBudgets) v.id: v.toMap()});
      await recurring.putAll({
        for (final v in restoredRecurring) v.id: v.toMap(),
      });
      await quickExpenses.putAll({
        for (final v in restoredQuickExpenses) v.id: v.toMap(),
      });
      await ensureSeeded();

      // Read-back sanity: what landed must match what was validated
      // (seeded defaults only ever fill boxes the backup left empty).
      if (customers.length != restoredCustomers.length ||
          subscriptions.length != restoredSubscriptions.length ||
          transactions.length != restoredTransactions.length ||
          smsRules.length != restoredSmsRules.length ||
          budgets.length != restoredBudgets.length ||
          recurring.length != restoredRecurring.length ||
          (restoredCategories.isNotEmpty &&
              categories.length != restoredCategories.length) ||
          (restoredPlans.isNotEmpty && plans.length != restoredPlans.length) ||
          (restoredQuickExpenses.isNotEmpty &&
              quickExpenses.length != restoredQuickExpenses.length)) {
        throw StateError('Restore verification failed.');
      }
    } catch (error, stackTrace) {
      // Roll back to the snapshot so a failed restore leaves the ledger
      // exactly as it was. If even the rollback fails there is nothing
      // further to try; surface the original error either way.
      try {
        for (final box in boxes) {
          await box.clear();
          await box.putAll(snapshot[box]!);
        }
      } catch (_) {
        // Best effort only; the original error is the useful one.
      }
      try {
        await _finishSafeOperation();
      } catch (_) {}
      Error.throwWithStackTrace(error, stackTrace);
    }
    await _finishSafeOperation();
    return RestoreReport(repairs: repairs);
  }

  /// Oldest and newest dates a backup may carry (1900-01-01 and
  /// 2100-01-01 UTC, epoch millis).
  static const int minBackupDateMs = -2208988800000;
  static const int maxBackupDateMs = 4102444800000;

  /// Settings-level validation for a restore: the currency table is the
  /// one part of settings every amount in the file depends on, so a bad
  /// rate or a missing base currency must reject the whole file.
  static void _validateRestoredSettings(
    Map<String, dynamic> raw,
    AppSettings settings,
  ) {
    final currenciesRaw = raw['currencies'];
    if (currenciesRaw != null) {
      if (currenciesRaw is! List || currenciesRaw.isEmpty) {
        throw const FormatException('Invalid currencies in backup settings.');
      }
      final codes = <String>{};
      for (final entry in currenciesRaw) {
        if (entry is! Map) {
          throw const FormatException('Invalid currency in backup settings.');
        }
        final code = entry['code'];
        if (code is! String || code.trim().isEmpty || !codes.add(code)) {
          throw const FormatException(
            'Missing or duplicate currency code in backup settings.',
          );
        }
        final rate = entry['rateToBase'];
        if (rate is! num || !rate.isFinite || rate <= 0) {
          throw FormatException(
            'Invalid exchange rate for $code in backup settings.',
          );
        }
        final decimals = entry['decimals'];
        if (decimals != null &&
            (decimals is! num || decimals < 0 || decimals > 8)) {
          throw FormatException(
            'Invalid decimals for $code in backup settings.',
          );
        }
      }
    }
    final base = settings.currencies
        .where((c) => c.code == settings.baseCurrency)
        .firstOrNull;
    if (base == null) {
      throw const FormatException(
        'The base currency is missing from the backup settings.',
      );
    }
    if (base.rateToBase != 1) {
      throw const FormatException(
        'The base currency rate must be 1 in the backup settings.',
      );
    }
    if (!settings.openingCash.isFinite) {
      throw const FormatException('Invalid opening cash in backup settings.');
    }
    if (settings.reminderDays < 0 || settings.reminderDays > 365) {
      throw const FormatException('Invalid reminder days in backup settings.');
    }
    if (settings.reminderHour < 0 ||
        settings.reminderHour > 23 ||
        settings.reminderMinute < 0 ||
        settings.reminderMinute > 59) {
      throw const FormatException('Invalid reminder time in backup settings.');
    }
  }

  static dynamic _deepCopy(dynamic value) {
    if (value is Map) {
      return <dynamic, dynamic>{
        for (final entry in value.entries) entry.key: _deepCopy(entry.value),
      };
    }
    if (value is List) return value.map(_deepCopy).toList();
    return value;
  }

  // ---------- App-lock attempt throttle (device-local) ----------
  static const _pinFailuresKey = 'pinFailedAttempts';
  static const _pinLockedUntilKey = 'pinLockedUntilMs';
  static const _pinLockMsKey = 'pinLockDurationMs';
  static const _pinLockElapsedStartKey = 'pinLockElapsedStartMs';
  static const _pinLastFailureKey = 'pinLastFailureMs';

  /// Consecutive wrong PINs and the current lockout, if any.
  /// Kept in `meta`, outside settings, so it never enters a backup file
  /// and a restore cannot reset the throttle.
  ///
  /// [lockedUntil] is wall-clock and only used for display and as a
  /// fallback. The lockout itself is enforced on a clock the user cannot
  /// set: [lockMs] is its length and [lockElapsedStart] the device's
  /// time-since-boot when it began (null where that clock is unavailable).
  /// [lastFailureAt] detects the wall clock being moved backwards.
  ({
    int failures,
    DateTime? lockedUntil,
    int? lockMs,
    int? lockElapsedStart,
    DateTime? lastFailureAt,
  })
  pinAttemptState() {
    final failures = (meta.get(_pinFailuresKey) as num?)?.toInt() ?? 0;
    final lockedMs = (meta.get(_pinLockedUntilKey) as num?)?.toInt();
    final lastMs = (meta.get(_pinLastFailureKey) as num?)?.toInt();
    return (
      failures: failures < 0 ? 0 : failures,
      lockedUntil: lockedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lockedMs),
      lockMs: (meta.get(_pinLockMsKey) as num?)?.toInt(),
      lockElapsedStart: (meta.get(_pinLockElapsedStartKey) as num?)?.toInt(),
      lastFailureAt: lastMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastMs),
    );
  }

  Future<void> savePinAttemptState({
    required int failures,
    DateTime? lockedUntil,
    int? lockMs,
    int? lockElapsedStart,
    DateTime? lastFailureAt,
  }) => _savePinAttemptState((
    failures: failures,
    lockedUntil: lockedUntil,
    lockMs: lockMs,
    lockElapsedStart: lockElapsedStart,
    lastFailureAt: lastFailureAt,
  ));

  Future<void> _savePinAttemptState(
    ({
      int failures,
      DateTime? lockedUntil,
      int? lockMs,
      int? lockElapsedStart,
      DateTime? lastFailureAt,
    })
    state,
  ) {
    // One putAll so every key lands in memory (and in the write queue)
    // synchronously: a reader immediately after a wrong PIN — or an
    // app restart racing the disk write — sees the new throttle state,
    // never part of it. Null means "no lockout" on read-back.
    return meta.putAll({
      _pinFailuresKey: state.failures < 0 ? 0 : state.failures,
      _pinLockedUntilKey: state.lockedUntil?.millisecondsSinceEpoch,
      _pinLockMsKey: state.lockMs,
      _pinLockElapsedStartKey: state.lockElapsedStart,
      _pinLastFailureKey: state.lastFailureAt?.millisecondsSinceEpoch,
    });
  }

  // ---------- Record-sales consumed ids (device-local) ----------
  static const _recordSalesConsumedKey = 'recordSalesConsumedEventIds';

  /// How many recorded link-event ids are remembered for
  /// deduplication. Oldest ids fall off the end: a link re-opened
  /// after a thousand newer sales could queue its events again, but
  /// the sale form's deterministic operation id still lands on the
  /// original sale instead of recording a second one.
  static const int recordSalesConsumedCap = 1000;

  /// Ids of `poolland://record-sales` events already recorded,
  /// oldest first. Kept in `meta`, outside settings and outside
  /// backups like the PIN throttle: it describes this phone's import
  /// history, and a restore must not resurrect already-recorded
  /// sales as fresh queue entries (see the restore path, which
  /// carries the list across). `clearAll` wipes it with the ledger
  /// it deduplicates.
  List<String> loadRecordSalesConsumedIds() {
    final raw = meta.get(_recordSalesConsumedKey);
    if (raw is! List) return const [];
    final ids = <String>[];
    for (final entry in raw) {
      if (entry is String && entry.isNotEmpty && !ids.contains(entry)) {
        ids.add(entry);
      }
    }
    return ids.length <= recordSalesConsumedCap
        ? ids
        : ids.sublist(ids.length - recordSalesConsumedCap);
  }

  /// Remember [eventId] as recorded; returns the stored list.
  Future<List<String>> markRecordSalesConsumed(String eventId) async {
    final ids = loadRecordSalesConsumedIds().toList()
      ..remove(eventId)
      ..add(eventId);
    final capped = ids.length <= recordSalesConsumedCap
        ? ids
        : ids.sublist(ids.length - recordSalesConsumedCap);
    await meta.put(_recordSalesConsumedKey, capped);
    return capped;
  }

  /// Forget [eventId] (the user undid its sale); returns the list.
  Future<List<String>> unmarkRecordSalesConsumed(String eventId) async {
    final ids = loadRecordSalesConsumedIds().toList()..remove(eventId);
    await meta.put(_recordSalesConsumedKey, ids);
    return ids;
  }

  Future<void> close() async {
    await customers.close();
    await subscriptions.close();
    await transactions.close();
    await categories.close();
    await plans.close();
    await meta.close();
    await smsState.close();
    await smsRules.close();
    await budgets.close();
    await recurring.close();
    await quickExpenses.close();
  }

  // ---------- Bank SMS ----------
  /// Review status for each SMS: compact key → status.
  /// Possible statuses: approved | rejected | duplicate.
  Map<String, String> loadSmsState() {
    final out = <String, String>{};
    for (final e in smsState.values) {
      if (e is! Map) continue;
      final m = Map<String, dynamic>.from(e);
      final key = m['key'] as String?;
      final status = m['status'] as String?;
      if (key != null && status != null) out[key] = status;
    }
    return out;
  }

  /// Full local review history. Older status-only records remain valid for
  /// duplicate prevention but cannot be shown because their SMS body was not
  /// stored by earlier app versions.
  List<SmsHistoryEntry> loadSmsHistory() {
    final out = <SmsHistoryEntry>[];
    for (final e in smsState.values) {
      if (e is! Map) continue;
      try {
        final m = Map<String, dynamic>.from(e);
        final status = m['status'];
        if (status != SmsHistoryEntry.approvedStatus &&
            status != SmsHistoryEntry.rejectedStatus &&
            status != SmsHistoryEntry.duplicateStatus) {
          continue;
        }
        if (m['message'] is! Map) continue;
        out.add(SmsHistoryEntry.fromMap(m));
      } catch (_) {
        // A malformed history entry should not prevent the SMS feature from
        // loading or block the rest of the local database.
      }
    }
    return out..sort((a, b) => b.reviewedAt.compareTo(a.reviewedAt));
  }

  Future<void> setSmsState(
    String key,
    String status, {
    SmsHistoryEntry? history,
  }) {
    final previous = smsState.get(key);
    final record = previous is Map
        ? Map<String, dynamic>.from(previous)
        : <String, dynamic>{};
    if (history != null) record.addAll(history.toMap());
    record.addAll({
      'key': key,
      'status': status,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    return smsState.put(key, record);
  }

  Future<void> deleteSmsState(String key) => smsState.delete(key);

  // ---------- SMS body retention ----------
  static const _smsBodyRetentionKey = 'smsBodyRetentionDays';

  /// Default retention for the text of reviewed bank SMS: keep it
  /// forever. Deleting the text is irreversible — a pruned message
  /// can never be reviewed or restored again — so it is opt-in only:
  /// the user must explicitly pick a retention period in the SMS
  /// page before anything is dropped. (An explicit earlier choice
  /// stored in `meta` is untouched by this default.)
  static const int defaultSmsBodyRetentionDays = 0;

  /// Days to keep the text of reviewed SMS; 0 keeps it forever. Stored in
  /// `meta`, and carried in backups (see [exportAll]) so a restore
  /// cannot silently reset the choice; a backup without it preserves
  /// the local choice instead.
  int smsBodyRetentionDays() {
    final v = (meta.get(_smsBodyRetentionKey) as num?)?.toInt();
    if (v == null || v < 0) return defaultSmsBodyRetentionDays;
    return v;
  }

  Future<void> setSmsBodyRetentionDays(int days) =>
      meta.put(_smsBodyRetentionKey, days < 0 ? 0 : days);

  /// Blank the message text (and sender) of review records older than the
  /// retention period. Records themselves stay, so a pruned message is
  /// still recognized as already reviewed and is never queued again.
  /// Returns how many records were pruned.
  Future<int> pruneSmsBodies({DateTime? now, int? retentionDays}) async {
    final days = retentionDays ?? smsBodyRetentionDays();
    if (days <= 0) return 0;
    final cutoff = (now ?? DateTime.now())
        .subtract(Duration(days: days))
        .millisecondsSinceEpoch;
    final updates = <dynamic, dynamic>{};
    for (final key in smsState.keys) {
      final e = smsState.get(key);
      if (e is! Map) continue;
      final at = (e['at'] as num?)?.toInt();
      if (at == null || at > cutoff) continue;
      final message = e['message'];
      if (message is! Map) continue;
      final body = '${message['body'] ?? ''}';
      if (body.isEmpty && e['bodyPruned'] == true) continue;
      final record = Map<String, dynamic>.from(e);
      record['message'] = {
        ...Map<String, dynamic>.from(message),
        'body': '',
        'address': '',
      };
      record['bodyPruned'] = true;
      updates[key] = record;
    }
    if (updates.isEmpty) return 0;
    await smsState.putAll(updates);
    return updates.length;
  }

  Future<void> clearSmsState() => smsState.clear();

  /// Custom rules for banks not included in the built-in list.
  List<BankRule> loadSmsRules() {
    final out = <BankRule>[];
    out.addAll(_decodeBox(smsRules, BankRule.fromMap));
    return out;
  }

  Future<void> putSmsRule(BankRule rule) => smsRules.put(rule.id, rule.toMap());

  Future<void> deleteSmsRule(String id) => smsRules.delete(id);

  // ---------- Personal finance ----------
  List<Budget> loadBudgets() {
    final out = <Budget>[];
    out.addAll(_decodeBox(budgets, Budget.fromMap));
    return out;
  }

  Future<void> putBudget(Budget b) => budgets.put(b.id, b.toMap());

  Future<void> deleteBudget(String id) => budgets.delete(id);

  List<RecurringRule> loadRecurring() {
    final out = <RecurringRule>[];
    out.addAll(_decodeBox(recurring, RecurringRule.fromMap));
    return out;
  }

  Future<void> putRecurring(RecurringRule r) => recurring.put(r.id, r.toMap());

  Future<void> deleteRecurring(String id) => recurring.delete(id);

  List<QuickExpense> loadQuickExpenses() {
    final out = <QuickExpense>[];
    out.addAll(_decodeBox(quickExpenses, QuickExpense.fromMap));
    return out..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  }

  Future<void> putQuickExpense(QuickExpense q) =>
      quickExpenses.put(q.id, q.toMap());

  Future<void> deleteQuickExpense(String id) => quickExpenses.delete(id);
}
