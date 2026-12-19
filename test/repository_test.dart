import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/sms/bank_rules.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vpnledger_test');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.reload();
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  test('Preset helpers follow real usage', () async {
    final cats = repo.categoriesOf(TxnKind.expense);
    final a = cats[0];
    final b = cats[1];
    Txn mk(Category c, int day, [String note = '']) => Txn(
      id: 't$day${c.id}',
      kind: TxnKind.expense,
      amount: 1000,
      date: DateTime(2026, 1, day),
      createdAt: DateTime(2026, 1, day),
      categoryId: c.id,
      note: note,
    );
    await repo.addTxn(mk(a, 3));
    await repo.addTxn(mk(a, 2, 'x'));
    await repo.addTxn(mk(b, 1));

    expect(repo.topCategories(TxnKind.expense).first.id, a.id);
    final recent = repo.recentDistinctTxns(4);
    expect(recent, hasLength(3));
    expect(recent.first.date, DateTime(2026, 1, 3));
    expect(repo.topCustomers(), isEmpty);
  });

  test('Initial data is seeded', () {
    expect(repo.categoriesOf(TxnKind.income), isNotEmpty);
    expect(repo.categoriesOf(TxnKind.expense), isNotEmpty);
    expect(repo.plans, isNotEmpty);
    expect(repo.settings.baseCurrency, 'IRT');
    expect(repo.settings.languageCode, 'fa');
    expect(repo.scopeFilter, TxnScope.business);
  });

  test('Legacy SMS access settings are ignored', () async {
    // SMS access is controlled by Android runtime permission, not a setting in
    // the backup. Older backups may carry obsolete flags; they are ignored.
    final legacy = Map<String, dynamic>.from(store.loadSettings().toMap())
      ..['smsEnabled'] = true
      ..['smsNotify'] = true
      ..['smsSyncDays'] = 30;
    final restored = AppSettings.fromMap(legacy);
    expect(restored.disabledSmsRuleIds, isEmpty);
  });

  test('SMS rule enablement defaults on and persists per rule', () async {
    expect(repo.isSmsRuleEnabled('melat'), isTrue);
    expect(
      AppSettings.fromMap({'disabledSmsRuleIds': <String>[]}).disabledSmsRuleIds,
      isEmpty,
      reason: 'Legacy settings keep every built-in rule enabled',
    );

    final sms = SmsParser.parse(
      SmsMessage(
        id: 'mellat-pending',
        address: 'BANKMELAT',
        body: 'واریز مبلغ 100,000 ریال',
        date: J.today,
      ),
    );
    repo.smsSuggestions = [sms];

    await repo.setSmsRuleEnabled('melat', false);
    expect(repo.isSmsRuleEnabled('melat'), isFalse);
    expect(repo.settings.disabledSmsRuleIds, contains('melat'));
    expect(repo.smsSuggestions, isEmpty);
    expect(
      repo.transactions,
      isEmpty,
      reason: 'Changing a rule never records a transaction',
    );

    await repo.reload();
    expect(repo.isSmsRuleEnabled('melat'), isFalse);
    await repo.setSmsRuleEnabled('melat', true);
    expect(repo.isSmsRuleEnabled('melat'), isTrue);
    expect(repo.settings.disabledSmsRuleIds, isNot(contains('melat')));
  });

  test('Sale records income, customer debt, and cash received', () async {
    final customer = await repo.addCustomer(name: 'Reza');
    await repo.sellSubscription(
      customer: customer,
      title: 'One month, 50 GB',
      price: 500000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.addMonths(J.today, 1), -1),
      received: 200000,
    );

    final fresh = repo.customerById(customer.id)!;
    expect(
      repo.balanceOf(fresh),
      300000,
      reason: '500 credit sale − 200 received',
    );
    expect(repo.transactions.length, 2);
    expect(repo.subsOfCustomer(customer.id).length, 1);

    final s = repo.summary();
    expect(s.income, 200000);
    expect(s.sales, 500000);
    expect(s.received, 200000);
    expect(s.profit, 200000);
    expect(s.cashIn, 200000);
  });

  test('An unrecognized SMS cannot be approved as a transaction', () async {
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'unknown-sms',
        address: 'UNKNOWN-SENDER',
        body: 'واریز مبلغ 100,000 تومان',
        date: J.today,
      ),
    );

    expect(sms.isTransaction, isFalse);
    expect(
      await repo.approveSms(sms, scope: TxnScope.business),
      isNull,
    );
    expect(repo.transactions, isEmpty);
  });

  test('A received SMS is recorded in the selected personal scope', () async {
    final incomeCategory = repo
        .categoriesOf(TxnKind.income, scope: TxnScope.personal)
        .first;
    final businessCategory = repo.categoriesOf(TxnKind.income).first;
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'personal-sms',
        address: 'BANKMELAT',
        body: 'واریز مبلغ 100,000 تومان',
        date: J.today,
      ),
    );

    final txn = (await repo.approveSms(
      sms,
      kind: TxnKind.income,
      categoryId: businessCategory.id,
      scope: TxnScope.personal,
    ))!;

    expect(txn.scope, TxnScope.personal);
    expect(txn.kind, TxnKind.income);
    expect(txn.categoryId, incomeCategory.id);
    expect(repo.summary(scope: TxnScope.personal).income, 100000);
    expect(repo.summary(scope: TxnScope.business).income, 0);
    expect(store.loadSmsState(), containsPair(sms.key, 'approved'));
    expect(repo.smsHistory, hasLength(1));
    expect(repo.smsHistory.single.wasRecorded, isTrue);
    expect(repo.smsHistory.single.message.body, sms.message.body);
    expect(repo.smsHistory.single.transactionId, txn.id);
    expect(sms.key, matches(RegExp(r'^v2:[0-9a-f]{64}$')));
  });

  test('Rejected SMS remains in review history but creates no transaction', () async {
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'rejected-sms',
        address: 'BANKMELAT',
        body: 'برداشت مبلغ 75,000 تومان',
        date: J.today,
      ),
    );
    repo.smsSuggestions = [sms];

    await repo.rejectSms(sms);

    expect(repo.smsSuggestions, isEmpty);
    expect(repo.smsHistory, hasLength(1));
    expect(repo.smsHistory.single.wasRejected, isTrue);
    expect(repo.smsHistory.single.message.body, sms.message.body);
    expect(repo.transactions, isEmpty);
    expect(
      store.exportAll().keys,
      isNot(contains('smsState')),
      reason: 'Review history stays on the device and out of backups',
    );
  });

  test('A customer SMS receipt clears debt and is recognized as income', () async {
    final customer = await repo.addCustomer(
      name: 'SMS customer',
      bankIdentifiers: ['1234'],
    );
    await repo.sellSubscription(
      customer: customer,
      title: 'One month VPN',
      price: 500000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.today, 30),
    );
    final incomeCategory = repo.categoriesOf(TxnKind.income).first;
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'business-sms',
        address: 'BANKMELAT',
        body: 'واریز مبلغ 200,000 تومان کارت 6104********1234',
        date: J.today,
      ),
    );

    final txn = (await repo.approveSms(
      sms,
      categoryId: incomeCategory.id,
      amount: 200000,
      scope: TxnScope.business,
    ))!;

    expect(txn.kind, TxnKind.receive);
    expect(txn.scope, TxnScope.business);
    expect(txn.categoryId, incomeCategory.id);
    expect(repo.balanceOf(repo.customerById(customer.id)!), 300000);
    expect(repo.summary(scope: TxnScope.business).income, 200000);
    expect(repo.summary(scope: TxnScope.business).sales, 500000);
  });

  test('Approving an SMS can renew an existing subscription or create a new plan subscription', () async {
    final customer = await repo.addCustomer(name: 'Settled Customer');
    final firstSub = await repo.sellSubscription(
      customer: customer,
      title: 'One month VPN',
      price: 300000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.today, 30),
      received: 300000,
    );
    expect(repo.balanceOf(repo.customerById(customer.id)!), 0);
    expect(repo.subsOfCustomer(customer.id).length, 1);

    final sms = SmsParser.parse(
      SmsMessage(
        id: 'renew-sms',
        address: 'BANKMELAT',
        body: 'واریز مبلغ 300,000 تومان',
        date: J.today,
      ),
    );
    await repo.approveSms(
      sms,
      customer: customer,
      kind: TxnKind.income,
      amount: 300000,
      scope: TxnScope.business,
      renewSubscriptionTarget: firstSub,
    );

    expect(repo.subsOfCustomer(customer.id).length, 2);
    expect(repo.balanceOf(repo.customerById(customer.id)!), 0);
  });

  test('Renewal starts the day after the previous subscription ends', () async {
    final customer = await repo.addCustomer(name: 'Maryam');
    final first = await repo.sellSubscription(
      customer: customer,
      title: 'One month',
      price: 300000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.addMonths(J.today, 1), -1),
    );
    final renewed = await repo.renewSubscription(
      first,
      price: 350000,
      received: 350000,
    );

    expect(renewed.startDate, J.addDays(first.endDate, 1));
    expect(repo.subsOfCustomer(customer.id).length, 2);
    expect(repo.balanceOf(repo.customerById(customer.id)!), 300000);
  });

  test(
    'early renewal money is dated today, period starts after expiry',
    () async {
      final customer = await repo.addCustomer(name: 'Early renewer');
      final first = await repo.sellSubscription(
        customer: customer,
        title: '2 months, 50 GB',
        price: 440000,
        currencyCode: 'IRT',
        start: J.addDays(J.today, -58),
        end: J.addDays(J.today, 2),
        received: 440000,
      );
      // Renewed today (27 Azar in the screenshot), new period starts
      // in 3 days (30 Azar); partial payment.
      final renewed = await repo.renewSubscription(
        first,
        price: 440000,
        received: 200000,
        operationId: 'early-renew-1',
      );
      expect(renewed.startDate, J.addDays(J.today, 3));
      final money = repo.transactions
          .where((t) => t.subscriptionId == renewed.id)
          .toList();
      expect(money, hasLength(2));
      for (final t in money) {
        expect(t.date, J.today, reason: '${t.kind} dated sale day');
      }
      expect(
        money.singleWhere((t) => t.kind == TxnKind.income).credit,
        isTrue,
      );
      expect(
        money.singleWhere((t) => t.kind == TxnKind.receive).amount,
        200000,
      );
      // Idempotent retry reuses rows, dates unchanged.
      final again = await repo.renewSubscription(
        first,
        price: 440000,
        received: 200000,
        operationId: 'early-renew-1',
      );
      expect(again.id, renewed.id);
      expect(
        repo.transactions.where((t) => t.subscriptionId == renewed.id),
        hasLength(2),
      );
    },
  );

  test(
    'reset renewal refreshes previous subscription in place, '
    'money today, undo restores exactly',
    () async {
      final customer = await repo.addCustomer(name: 'Reset renewer');
      final first = await repo.sellSubscription(
        customer: customer,
        title: '2 months, 50 GB',
        price: 440000,
        currencyCode: 'IRT',
        start: J.addDays(J.today, -58),
        end: J.addDays(J.today, 2),
        received: 440000,
        dataLimitGb: 50,
        usedGb: 42.5,
        note: 'old note',
      );
      final beforeTxns = repo.transactions.length;
      final result = await repo.resetRenewSubscription(
        previous: first,
        title: '2 months, 50 GB',
        price: 440000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.addMonths(J.today, 2), -1),
        received: 200000, // partial
        dataLimitGb: 50,
        operationId: 'reset-renew-1',
      );
      // Same record, no new subscription.
      expect(result.subscription.id, first.id);
      expect(repo.subsOfCustomer(customer.id), hasLength(1));
      final sub = repo.subscriptionById(first.id)!;
      expect(sub.usedGb, 0);
      expect(sub.dataLimitGb, 50);
      expect(sub.startDate, J.today);
      expect(sub.endDate, J.addDays(J.addMonths(J.today, 2), -1));
      expect(sub.createdAt, first.createdAt);
      // Money today: credit income + partial receive, debt remains.
      final money = repo.transactions
          .where((t) => result.transactionIds.contains(t.id))
          .toList();
      expect(money, hasLength(2));
      for (final t in money) {
        expect(t.date, J.today);
        expect(t.subscriptionId, first.id);
      }
      expect(repo.balanceOf(repo.customerById(customer.id)!), 240000);
      // Idempotent retry: no duplicate money rows.
      await repo.resetRenewSubscription(
        previous: first,
        title: '2 months, 50 GB',
        price: 440000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.addMonths(J.today, 2), -1),
        received: 200000,
        dataLimitGb: 50,
        operationId: 'reset-renew-1',
      );
      expect(repo.transactions.length, beforeTxns + 2);
      // Undo: exact previous subscription back, only new money gone,
      // original sale rows untouched.
      await repo.undoResetRenewal(result);
      final restored = repo.subscriptionById(first.id)!;
      expect(restored.startDate, first.startDate);
      expect(restored.endDate, first.endDate);
      expect(restored.usedGb, 42.5);
      expect(restored.note, 'old note');
      expect(repo.transactions.length, beforeTxns);
      expect(repo.balanceOf(repo.customerById(customer.id)!), 0);
    },
  );

  test('reset renewal credit-only records debt, no receive row', () async {
    final customer = await repo.addCustomer(name: 'Reset credit');
    final first = await repo.sellSubscription(
      customer: customer,
      title: '1 month, 50 GB',
      price: 190000,
      currencyCode: 'IRT',
      start: J.addDays(J.today, -20),
      end: J.addDays(J.today, 10),
      received: 190000,
      dataLimitGb: 50,
      usedGb: 50,
    );
    final result = await repo.resetRenewSubscription(
      previous: first,
      title: '1 month, 50 GB',
      price: 190000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.addMonths(J.today, 1), -1),
      received: 0,
      operationId: 'reset-credit-1',
    );
    final money = repo.transactions
        .where((t) => result.transactionIds.contains(t.id))
        .toList();
    expect(money, hasLength(1));
    expect(money.single.kind, TxnKind.income);
    expect(money.single.credit, isTrue);
    expect(repo.balanceOf(repo.customerById(customer.id)!), 190000);
    expect(repo.subscriptionById(first.id)!.usedGb, 0);
  });

  test('credit-only future-start sale is dated the sale day', () async {
    final customer = await repo.addCustomer(name: 'Credit buyer');
    final sold = await repo.sellSubscription(
      customer: customer,
      title: 'Future start',
      price: 190000,
      currencyCode: 'IRT',
      start: J.addDays(J.today, 5),
      end: J.addDays(J.today, 35),
    );
    expect(sold.startDate, J.addDays(J.today, 5));
    final income = repo.transactions.singleWhere(
      (t) => t.subscriptionId == sold.id,
    );
    expect(income.date, J.today);
    expect(income.credit, isTrue);
  });

  test('A customer payment reduces their balance', () async {
    final customer = await repo.addCustomer(name: 'Hossein');
    await repo.sellSubscription(
      customer: customer,
      title: 'Service',
      price: 400000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.today, 30),
    );
    await repo.addPayment(
      customer: repo.customerById(customer.id)!,
      amount: 150000,
      currencyCode: 'IRT',
      date: J.today,
    );

    expect(repo.balanceOf(repo.customerById(customer.id)!), 250000);
    expect(repo.totals.receivable, 250000);
  });

  test('Partial payment of a credit expense reduces payable without double expense', () async {
    final vendor = await repo.addCustomer(name: 'Server vendor');
    await repo.addTxn(
      repo.buildTxn(
        kind: TxnKind.expense,
        amount: 100000,
        currency: 'IRT',
        date: J.today,
        customerId: vendor.id,
        credit: true,
        categoryId: repo.defaultExpenseCategoryId,
        note: 'Server invoice',
      ),
    );
    await repo.addPayment(
      customer: repo.customerById(vendor.id)!,
      amount: 40000,
      currencyCode: 'IRT',
      date: J.today,
      isReceive: false,
    );

    final current = repo.customerById(vendor.id)!;
    final summary = repo.summary();
    expect(repo.balanceOf(current), -60000);
    expect(summary.expense, 100000); // recorded obligation
    expect(summary.expensePaid, 40000);
    expect(summary.profit, -40000); // cash basis: only what was paid
    expect(summary.cashOut, 40000);
    expect(
      repo.transactions.any((t) => t.kind == TxnKind.payablePayment),
      isTrue,
    );
  });

  test('Language preference survives backup restoration', () async {
    await repo.updateSettings(repo.settings.copyWith(languageCode: 'en'));
    final backup = repo.exportData();
    await repo.wipeAll();
    await repo.importData(backup);

    expect(repo.settings.languageCode, 'en');
  });

  test('Device notification sound is saved locally but omitted from backups', () async {
    const soundUri = 'content://media/external/audio/media/123';
    await repo.updateSettings(
      repo.settings.copyWith(
        notificationSoundUri: soundUri,
        notificationSoundName: 'Custom tone',
      ),
    );

    expect(repo.settings.notificationSoundUri, soundUri);
    final backup = repo.exportData();
    final backupSettings = Map<String, dynamic>.from(backup['settings'] as Map);
    expect(backupSettings.containsKey('notificationSoundUri'), isFalse);
    expect(backupSettings.containsKey('notificationSoundName'), isFalse);

    await repo.reload();
    expect(repo.settings.notificationSoundUri, soundUri);
  });

  test('Invalid backup is rejected without erasing current data', () async {
    final customer = await repo.addCustomer(name: 'Keep me');
    await expectLater(
      repo.importData({'app': 'not_poolland', 'schema': 1}),
      throwsFormatException,
    );
    expect(repo.customerById(customer.id)?.name, 'Keep me');
  });

  test('A backup holding a nameless customer is rejected', () async {
    final customer = await repo.addCustomer(name: 'Keep me');
    final before = repo.customers.length;
    final backup = repo.exportData();
    // The entry form refuses an empty name, but a hand-edited or foreign file
    // never went through it — and one blank name used to be enough to take the
    // customers list down with a red screen on every launch.
    backup['customers'] = (List<Map>.from(backup['customers'] as List))
      ..add({'id': 'ghost', 'name': '   ', 'createdAt': 0});

    await expectLater(repo.importData(backup), throwsFormatException);
    // Rejected before anything was cleared, so the ledger is untouched.
    expect(repo.customers, hasLength(before));
    expect(repo.customerById(customer.id)?.name, 'Keep me');
  });

  test('A record with no name key decodes as empty, not as "null"', () {
    final decoded = Customer.fromMap({'id': 'c1'});
    expect(decoded.name, isEmpty);
    expect(decoded.initial, '؟');
  });

  test('The contact avatar never asks an empty name for a character', () {
    final at = DateTime(2026, 10, 4);
    expect(
      Customer(id: 'c1', name: '', createdAt: at).initial,
      '؟',
    );
    expect(
      Customer(id: 'c1', name: '   ', createdAt: at).initial,
      '؟',
    );
    expect(Customer(id: 'c1', name: 'Alex', createdAt: at).initial, 'A');
    expect(Customer(id: 'c1', name: ' علی', createdAt: at).initial, 'ع');
    // Grapheme-aware: an emoji avatar stays one visible character.
    expect(
      Customer(id: 'c1', name: '👤 Ali', createdAt: at).initial,
      '👤',
    );
  });

  test(
    'Deleting a customer without data keeps history but detaches references',
    () async {
      final customer = await repo.addCustomer(name: 'Archive customer');
      final subscription = await repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 250000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 100000,
      );
      await repo.deleteCustomer(customer.id, withData: false);

      expect(repo.customerById(customer.id), isNull);
      expect(repo.subscriptions.any((s) => s.id == subscription.id), isFalse);
      expect(repo.transactions, hasLength(2));
      expect(repo.transactions.every((t) => t.customerId == null), isTrue);
      expect(repo.transactions.every((t) => t.subscriptionId == null), isTrue);
    },
  );

  test(
    'Deleting a subscription preserves and unlinks financial history',
    () async {
      final customer = await repo.addCustomer(name: 'Keep the sale');
      final subscription = await repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 250000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 100000,
      );
      final originalTransactionCount = repo.transactions.length;

      await repo.deleteSubscription(subscription.id);

      expect(repo.subscriptions.any((s) => s.id == subscription.id), isFalse);
      expect(repo.transactions, hasLength(originalTransactionCount));
      expect(repo.transactions.every((t) => t.subscriptionId == null), isTrue);
      expect(repo.balanceOf(repo.customerById(customer.id)!), 150000);
    },
  );

  test(
    'Deleting a plan in use archives it so renewals retain the duration',
    () async {
      final plan = await repo.addPlan(
        const Plan(
          id: 'archive-plan',
          name: 'Three months',
          price: 300000,
          durationValue: 3,
        ),
      );
      final customer = await repo.addCustomer(name: 'Renewal customer');
      final subscription = await repo.sellSubscription(
        customer: customer,
        plan: plan,
        title: plan.name,
        price: plan.price,
        currencyCode: plan.currency,
        start: J.today,
        end: plan.endFrom(J.today),
      );

      await repo.deletePlan(plan.id);
      expect(repo.planById(plan.id)?.archived, isTrue);
      final renewed = await repo.renewSubscription(subscription);
      expect(renewed.durationDays, greaterThan(85));
    },
  );

  test(
    'Recurring posting is idempotent after a stale last-posted marker',
    () async {
      final now = DateTime(2026, 10, 3);
      final rule = RecurringRule(
        id: 'daily-test-rule',
        title: 'Daily expense',
        kind: TxnKind.expense,
        amount: 1000,
        scope: TxnScope.personal,
        period: RecurringPeriod.daily,
        startDate: DateTime(2026, 10, 1),
      );
      await repo.addRecurring(rule);

      expect(await repo.postDueRecurring(now: now), 3);
      await repo.updateRecurring(
        rule,
      ); // Simulate a crash before lastPosted was saved.
      expect(await repo.postDueRecurring(now: now), 0);
      expect(
        repo.transactions.where((t) => t.note == 'Daily expense'),
        hasLength(3),
      );
    },
  );

  test('JSON backup and restore', () async {
    final c = await repo.addCustomer(name: 'Sara', phone: '09120000000');
    await repo.sellSubscription(
      customer: c,
      title: 'Subscription',
      price: 100000,
      currencyCode: 'IRT',
      start: J.today,
      end: J.addDays(J.today, 30),
    );
    final backup = repo.exportData();

    await repo.wipeAll();
    expect(repo.customers, isEmpty);

    await repo.importData(backup);
    expect(repo.customers.length, 1);
    expect(repo.transactions.length, 1);
    expect(repo.customerById(c.id)!.name, 'Sara');
    expect(repo.balanceOf(repo.customerById(c.id)!), 100000);
  });

  test('Custom plans survive backup restoration', () async {
    final plan = await repo.addPlan(
      const Plan(id: 'x', name: 'Custom plan', price: 123456, durationValue: 2),
    );
    expect(repo.plans.any((p) => p.id == plan.id), isTrue);

    final backup = repo.exportData();
    await repo.wipeAll();
    await repo.importData(backup);

    expect(
      repo.plans.any((p) => p.id == plan.id),
      isTrue,
      reason: 'User plans should not be lost during restoration',
    );
  });

  test('Setting, changing and clearing the app-lock PIN round-trips', () async {
    expect(repo.hasAppLock, isFalse);
    expect(repo.verifyPin('1379'), isFalse, reason: 'no lock means no unlock');

    await repo.setPin('1379');
    expect(repo.hasAppLock, isTrue);
    expect(repo.verifyPin('1379'), isTrue);
    expect(repo.verifyPin('9731'), isFalse);
    expect(repo.settings.pinHash, isNot(contains('1379')));

    await repo.setPin('96285');
    expect(repo.verifyPin('1379'), isFalse, reason: 'the old PIN is gone');
    expect(repo.verifyPin('96285'), isTrue);

    await repo.clearPin();
    expect(repo.hasAppLock, isFalse);
    expect(repo.settings.pinHash, isNull);

    // The lock survives a restart, so it is actually on disk.
    await repo.reload();
    await repo.setPin('5820');
    await repo.reload();
    expect(repo.verifyPin('5820'), isTrue);
  });

  test('A PIN that is not 4-8 digits is rejected', () async {
    // setPin is async, so the ArgumentError arrives as a failed future.
    await expectLater(repo.setPin('123'), throwsArgumentError);
    await expectLater(repo.setPin('123456789'), throwsArgumentError);
    await expectLater(repo.setPin('12a4'), throwsArgumentError);
    expect(repo.hasAppLock, isFalse);
  });

  test('A backup file never carries the app-lock PIN', () async {
    await repo.setPin('24681357');

    final backup = repo.exportData();
    final exported = backup['settings'] as Map<String, dynamic>;

    expect(exported.containsKey('pinHash'), isFalse);
    expect(backup.toString(), isNot(contains('24681357')));
    expect(backup.toString(), isNot(contains(repo.settings.pinHash!)));
  });

  test('Restoring a backup leaves this device\'s lock alone', () async {
    await repo.setPin('2468');
    final backup = repo.exportData();

    // Restoring data taken from another phone must not unlock this one...
    await repo.importData(backup);
    expect(repo.hasAppLock, isTrue);
    expect(repo.verifyPin('2468'), isTrue);

    // ...and dropping the lock must stay dropped after a restore.
    await repo.clearPin();
    await repo.importData(backup);
    expect(repo.hasAppLock, isFalse);
  });

  test('Biometric unlock is tied to the PIN and survives a restart', () async {
    // Without a PIN there is nothing for a fingerprint to skip past.
    expect(repo.biometricUnlock, isFalse);
    await repo.setBiometricUnlock(true);
    expect(
      repo.biometricUnlock,
      isFalse,
      reason: 'biometrics are a shortcut past the PIN, not a lock of their own',
    );

    await repo.setPin('1379');
    await repo.setBiometricUnlock(true);
    expect(repo.biometricUnlock, isTrue);

    await repo.reload();
    expect(repo.biometricUnlock, isTrue, reason: 'the setting is on disk');

    // Removing the lock must not leave biometrics armed, otherwise turning
    // the PIN back on would silently re-enable fingerprint unlock too.
    await repo.clearPin();
    expect(repo.biometricUnlock, isFalse);
    expect(repo.settings.biometricUnlock, isFalse);

    await repo.setPin('1379');
    expect(repo.biometricUnlock, isFalse);
  });

  test('A backup file never carries the biometric setting', () async {
    await repo.setPin('2468');
    await repo.setBiometricUnlock(true);

    final exported = repo.exportData()['settings'] as Map<String, dynamic>;
    expect(exported.containsKey('biometricUnlock'), isFalse);
    expect(exported.containsKey('pinHash'), isFalse);
  });

  test('Restoring a backup leaves biometric unlock alone', () async {
    await repo.setPin('2468');
    await repo.setBiometricUnlock(true);
    final backup = repo.exportData();

    await repo.importData(backup);
    expect(
      repo.biometricUnlock,
      isTrue,
      reason: 'a backup must not switch off this phone\'s fingerprint unlock',
    );

    await repo.setBiometricUnlock(false);
    await repo.importData(backup);
    expect(repo.biometricUnlock, isFalse, reason: 'and must not switch it on');
  });

  test('Custom SMS rules are saved and restored', () async {
    await repo.addSmsRule(
      const BankRule(id: 'r1', bankName: 'My Bank', senderHints: ['MYBANK']),
    );
    expect(repo.smsRules.length, 1);

    final backup = repo.exportData();
    await repo.wipeAll();
    await repo.importData(backup);
    expect(repo.smsRules.length, 1);
    expect(repo.smsRules.first.bankName, 'My Bank');

    await repo.deleteSmsRule('r1');
    expect(repo.smsRules, isEmpty);
  });

  test('Sample data references are valid (no orphan records)', () async {
    await repo.loadDemoData();

    final customerIds = repo.customers.map((c) => c.id).toSet();
    final orphans = repo.transactions
        .where(
          (t) => t.customerId != null && !customerIds.contains(t.customerId),
        )
        .length;
    expect(
      orphans,
      0,
      reason: 'No transaction should reference a deleted customer',
    );

    final planIds = repo.plans.map((p) => p.id).toSet();
    final badPlans = repo.subscriptions
        .where((s) => s.planId != null && !planIds.contains(s.planId))
        .length;
    expect(
      badPlans,
      0,
      reason:
          'Every subscription should reference a valid plan '
          '(otherwise one-tap renewal will fail)',
    );

    final categoryIds = repo.categories.map((c) => c.id).toSet();
    final badCategories = repo.transactions
        .where(
          (t) => t.categoryId != null && !categoryIds.contains(t.categoryId),
        )
        .length;
    expect(
      badCategories,
      0,
      reason: 'Sample transactions should reference valid categories',
    );
  });

  test('Sample data loads', () async {
    await repo.loadDemoData();
    expect(repo.customers.length, greaterThan(5));
    expect(repo.transactions.length, greaterThan(20));
    expect(repo.summary().income, greaterThan(0));
    expect(repo.totals.receivable, greaterThan(0));
  });

  test('Exchange rates are saved in settings', () async {
    await repo.upsertCurrency(
      const CurrencyDef(
        code: 'AED',
        name: 'UAE Dirham',
        symbol: 'AED',
        rateToBase: 35000,
        decimals: 2,
      ),
    );
    expect(repo.settings.currency('AED').rateToBase, 35000);

    final t = repo.buildTxn(
      kind: TxnKind.income,
      amount: 100,
      currency: 'AED',
      date: J.today,
    );
    expect(t.rateToBase, 35000);
  });

  group('Duplicate SMS collapse', () {
    ParsedSms blu(String id, String body, int minutesAfter) => ParsedSms(
      message: SmsMessage(
        id: id,
        address: 'BLU-BANK',
        body: body,
        date: DateTime(2026, 10, 1, 14, 24).add(
          Duration(minutes: minutesAfter),
        ),
      ),
      bankName: 'Sina Bank / Blu Bank',
      amount: 22000,
      direction: SmsDirection.withdraw,
    );

    test('A confirmation twin seconds later collapses into one card', () {
      // The echo repeats the balance, which proves it is the same event.
      final txn = blu('a', 'transaction done مانده 1,000,000', 0);
      final charge = blu('b', 'charge notice مانده 1,000,000', 0);
      final kept = AppRepository.collapseTwins([txn, charge]);
      expect(kept, hasLength(1));
      expect(kept.single.message.id, 'a');
      expect(AppRepository.isTwinSms(txn, charge), isTrue);
    });

    test('Same amount half an hour apart is a real second purchase', () {
      final first = blu('a', 'coffee', 0);
      final second = blu('b', 'coffee again', 30);
      expect(AppRepository.isTwinSms(first, second), isFalse);
      expect(AppRepository.collapseTwins([first, second]), hasLength(2));
    });

    test('Different amounts from the same sender are not twins', () {
      final small = blu('a', 'taxi', 0);
      final big = ParsedSms(
        message: SmsMessage(
          id: 'b',
          address: 'BLU-BANK',
          body: 'rent',
          date: DateTime(2026, 10, 1, 14, 25),
        ),
        bankName: 'Sina Bank / Blu Bank',
        amount: 900000,
        direction: SmsDirection.withdraw,
      );
      expect(AppRepository.isTwinSms(small, big), isFalse);
    });
  });

  group('Active SMS rules', () {
    test('Default rules include the built-in banks and their Persian names',
        () {
      final rules = repo.activeSmsRules;
      final mellat = rules.firstWhere((r) => r.senderHints.contains('MELLAT'));
      expect(AppLocalization.text(mellat.bankName, languageCode: 'fa'),
          'بانک ملت');
      expect(mellat.bodyHints.join(' '), contains('ملت'));
    });

    test('Disabled built-in rules are not active', () async {
      final disabled = {...repo.settings.disabledSmsRuleIds, 'melat'};
      await repo.updateSettings(
        repo.settings.copyWith(disabledSmsRuleIds: disabled.toList()..sort()),
      );
      final rules = repo.activeSmsRules;
      expect(rules.any((r) => r.senderHints.contains('MELLAT')), isFalse);
      expect(rules.any((r) => r.senderHints.contains('SEPAH')), isTrue);
    });

    test('Custom rules are active with their hints and label', () async {
      await repo.addSmsRule(
        const BankRule(
          id: 'q1',
          bankName: 'صندوق اعتباری',
          senderHints: ['CREDIT1'],
          bodyHints: ['صندوق'],
          custom: true,
        ),
      );
      final rules = repo.activeSmsRules;
      final custom = rules.firstWhere((r) => r.senderHints.contains('CREDIT1'));
      expect(AppLocalization.text(custom.bankName, languageCode: 'fa'),
          'صندوق اعتباری');
      expect(custom.bodyHints.join(' '), contains('صندوق'));
    });

    test('Built-in rules can be edited and reset to defaults', () async {
      expect(repo.isBuiltinSmsRuleModified('melli'), isFalse);
      await repo.addSmsRule(
        const BankRule(
          id: 'melli',
          bankName: 'بانک ملی ویژه',
          senderHints: ['BANKMELLI', '30009999'],
          bodyHints: ['بانک ملی'],
          custom: false,
        ),
      );
      expect(repo.isBuiltinSmsRuleModified('melli'), isTrue);
      final edited = repo.effectiveBuiltinRules.firstWhere((r) => r.id == 'melli');
      expect(edited.bankName, 'بانک ملی ویژه');
      expect(edited.senderHints, contains('30009999'));

      await repo.resetBuiltinSmsRule('melli');
      expect(repo.isBuiltinSmsRuleModified('melli'), isFalse);
      final reset = repo.effectiveBuiltinRules.firstWhere((r) => r.id == 'melli');
      expect(reset.bankName, 'Melli Bank');
    });

    test('Approving an SMS stores custom user note when provided', () async {
      final sms = ParsedSms(
        message: SmsMessage(
          id: 'sms-custom-note',
          address: 'BANK',
          body: 'برداشت مبلغ 95,000 تومان',
          date: DateTime.now(),
        ),
        bankName: 'Test Bank',
        amount: 95000,
        direction: SmsDirection.withdraw,
        confident: true,
      );
      final txn = await repo.approveSms(
        sms,
        scope: TxnScope.personal,
        note: 'خرید قهوه و شیرینی',
      );
      expect(txn, isNotNull);
      expect(txn!.note, 'خرید قهوه و شیرینی');
      expect(repo.smsHistoryForTxn(txn.id)?.message.id, 'sms-custom-note');
    });

    test('activeSubsOfCustomer filters superseded renewals and renewSubscription preserves custom note', () async {
      final customer = await repo.addCustomer(name: 'Saeed');
      final first = await repo.sellSubscription(
        customer: customer,
        title: 'VIP 1M',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.addMonths(J.today, 1), -1),
      );
      final renewed = await repo.renewSubscription(
        first,
        price: 350000,
        received: 350000,
        note: 'تمدید ویژه سعید',
      );

      expect(renewed.note, 'تمدید ویژه سعید');
      expect(repo.subsOfCustomer(customer.id).length, 2);
      final active = repo.activeSubsOfCustomer(customer.id);
      expect(active.length, 1);
      expect(active.first.id, renewed.id);
    });
  });
}
