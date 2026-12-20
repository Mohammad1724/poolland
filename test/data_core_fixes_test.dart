import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/money.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Regression tests for the data/accounting-core review (C1, H1–H3,
/// M1–M8, L1–L7).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_data_core');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.reload();
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Map<String, dynamic> backup() =>
      jsonDecode(jsonEncode(repo.exportData())) as Map<String, dynamic>;

  group('C1 backups the app makes always restore', () {
    test('delete category / contact cascade, then round-trip', () async {
      final customer = await repo.addCustomer(name: 'Sara');
      await repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 29),
        received: 100000,
      );
      final cat = await repo.addCategory(
        'Coffee',
        TxnKind.expense,
        scope: TxnScope.personal,
      );
      await repo.addBudget(
        Budget(id: 'b1', categoryId: cat.id, limit: 1000000),
      );
      await repo.addRecurring(
        RecurringRule(
          id: 'r1',
          title: 'Coffee beans',
          amount: 50000,
          categoryId: cat.id,
          customerId: customer.id,
          startDate: J.addDays(J.today, 10),
        ),
      );
      await repo.addQuickButton(
        QuickExpense(id: 'q1', label: 'Espresso', categoryId: cat.id),
      );

      await repo.deleteCategory(cat.id);
      expect(repo.budgets, isEmpty);
      expect(repo.recurringRules.single.categoryId, isNull);
      expect(
        repo.quickExpenses.firstWhere((q) => q.id == 'q1').categoryId,
        isNull,
      );

      await repo.deleteCustomer(customer.id);
      expect(repo.recurringRules.single.customerId, isNull);

      final report = await repo.importData(backup());
      expect(report.hadRepairs, isFalse, reason: '$report');
    });

    test('a pre-1970 date survives a round-trip', () async {
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.expense,
          amount: 1000,
          currency: 'IRT',
          date: DateTime(1965, 3, 1),
        ),
      );
      await repo.importData(backup());
      expect(repo.transactions.single.date, DateTime(1965, 3, 1));
    });
  });

  group('H1 foreign-currency balances are revalued', () {
    test('USD debt paid in USD after the rate moved settles at 0', () async {
      final c = await repo.addCustomer(name: 'Ali');
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.income,
          amount: 10,
          currency: 'USD',
          date: J.today,
          customerId: c.id,
          credit: true,
        ),
      );
      await repo.upsertCurrency(
        repo.settings.currency('USD').copyWith(rateToBase: 140000),
      );
      await repo.addPayment(
        customer: c,
        amount: 10,
        currencyCode: 'USD',
        date: J.today,
      );
      expect(repo.balanceOf(c), closeTo(0, 0.001));
      expect(repo.totals.payable, 0);
      expect(repo.creditorsList(), isEmpty);
      // Profit stays cash basis: the receipt is worth 1.4M on the day.
      expect(repo.summary().income, closeTo(1400000, 0.001));
    });

    test('an open USD debt follows today\'s rate', () async {
      final c = await repo.addCustomer(name: 'Reza');
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.income,
          amount: 10,
          currency: 'USD',
          date: J.today,
          customerId: c.id,
          credit: true,
        ),
      );
      await repo.upsertCurrency(
        repo.settings.currency('USD').copyWith(rateToBase: 150000),
      );
      expect(repo.balanceOf(c), closeTo(1500000, 0.001));
      expect(repo.totals.receivable, closeTo(1500000, 0.001));
    });
  });

  group('H2 recurring rules never stop', () {
    test('a 1000-day-old daily rule still posts and shows next due', () {
      final now = DateTime(2026, 12, 19);
      final rule = RecurringRule(
        id: 'd',
        title: 'Daily',
        amount: 1,
        period: RecurringPeriod.daily,
        startDate: J.addDays(now, -1000),
        lastPosted: J.addDays(now, -1),
      );
      expect(rule.pendingDues(now), [now]);
      expect(rule.nextDue(now), now);
      final weekly = RecurringRule(
        id: 'w',
        title: 'Weekly',
        amount: 1,
        period: RecurringPeriod.weekly,
        startDate: DateTime(2010, 1, 1),
        lastPosted: DateTime(2026, 12, 11),
      );
      expect(weekly.pendingDues(now), [DateTime(2026, 12, 18)]);
      expect(weekly.nextDue(now), DateTime(2026, 12, 18));
    });

    test('moving a monthly rule\'s day does not post twice in a month', () {
      final first = J.toDate(1405, 9, 1);
      final rule = RecurringRule(
        id: 'm',
        title: 'Rent',
        amount: 1,
        dayOfMonth: 15,
        startDate: J.toDate(1405, 1, 1),
        lastPosted: first,
      );
      expect(rule.pendingDues(J.toDate(1405, 9, 20)), isEmpty);
      expect(rule.nextDue(J.toDate(1405, 9, 20)), J.toDate(1405, 10, 15));
      expect(rule.pendingDues(J.toDate(1405, 10, 16)), [
        J.toDate(1405, 10, 15),
      ]);
    });
  });

  group('H3 safety copy', () {
    test('wipe keeps the PIN and leaves no safety copy behind', () async {
      await repo.addCustomer(name: 'Keep me');
      // Non-trivial PIN: setPin refuses easy guesses like 1234.
      await repo.setPin('2468');
      await repo.wipeAll();
      expect(repo.customers, isEmpty);
      expect(repo.hasAppLock, isTrue, reason: 'wipe must not drop the PIN');
      // The copy guards the wipe itself only: a finished wipe must not
      // leave a full copy of the erased ledger on the phone.
      expect(await repo.safetyCopyInfo(), isNull);
      expect(repo.safetyCopy, isNull);
      expect(await repo.restoreSafetyCopy(), isFalse);
      expect(repo.customers, isEmpty);
    });

    test('restore keeps a visible, deletable safety copy', () async {
      await repo.addCustomer(name: 'Before restore');
      final data = backup();
      await repo.addCustomer(name: 'Added later');
      await repo.importData(data);
      expect(repo.customers.single.name, 'Before restore');
      // The pre-restore state is kept as an undo, and the repository
      // cache Settings reads from knows about it.
      expect((await repo.safetyCopyInfo())?.reason, 'restore');
      expect(repo.safetyCopy?.reason, 'restore');
      expect(await repo.restoreSafetyCopy(), isTrue);
      expect(repo.customers, hasLength(2));
      await repo.deleteSafetyCopy();
      expect(await repo.safetyCopyInfo(), isNull);
      expect(repo.safetyCopy, isNull);
      expect(await repo.restoreSafetyCopy(), isFalse);
    });

    test('an interrupted restore is rolled back on next start', () async {
      await repo.addCustomer(name: 'Original');
      await store.writeSafetyCopy('restore', inProgress: true);
      // Simulate the app dying half-way through replacing the boxes.
      await store.customers.clear();
      await store.close();

      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      expect(store.recoveredInterruptedOperation, 'restore');
      expect(repo.customers.single.name, 'Original');
      // The guard copy is deleted once the rollback has landed.
      expect(await repo.safetyCopyInfo(), isNull);

      // The marker is cleared: the next start does not roll back again.
      await repo.addCustomer(name: 'New');
      await store.close();
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      expect(store.recoveredInterruptedOperation, isNull);
      expect(repo.customers, hasLength(2));
    });
  });

  group('M1 one bad record does not block startup', () {
    test('a malformed row is skipped, kept and exported', () async {
      await repo.addCustomer(name: 'Fine');
      await store.transactions.put('bad', {'id': 'bad', 'amount': 5});
      await store.customers.put('bad', 'not a map');
      await repo.reload();
      expect(repo.customers.single.name, 'Fine');
      expect(repo.quarantinedRecords, hasLength(2));
      expect(store.transactions.containsKey('bad'), isTrue);
      final exported = backup();
      expect(exported['quarantined'], hasLength(2));
      // The rest of the file still restores, and the report counts the
      // unreadable records it could not load back.
      final report = await repo.importData(exported);
      expect(
        report.repairs['Unreadable records in the file were not restored'],
        2,
      );
      expect(repo.customers.single.name, 'Fine');
    });
  });

  group('M2 legacy refund migration', () {
    test('legacy refunds are preserved exactly and listed for review',
        () async {
      final c = await repo.addCustomer(name: 'Old');
      final legacy = DateTime.utc(2026, 10, 5);
      Txn row(String id, TxnKind kind, double amount, int day) => Txn(
        id: id,
        kind: kind,
        amount: amount,
        date: DateTime(2026, 10, day),
        customerId: c.id,
        credit: kind == TxnKind.income,
        createdAt: legacy,
      );
      await store.putTxn(row('sale', TxnKind.income, 300, 1));
      // Fully covered by the outstanding debt — the old migration
      // guessed "debt cancellation" and flipped this row, erasing a
      // possible cash outflow from a closed month.
      await store.putTxn(row('cancel', TxnKind.refund, 300, 2));
      await store.putTxn(row('extra', TxnKind.refund, 50, 3));
      await store.meta.put('dataSchema', 1);
      await store.ensureSeeded();
      await repo.reload();

      // Nothing is rewritten: dates, amounts and cash/credit flags are
      // exactly as recorded, so closed-month profit cannot move.
      final cancel = repo.transactions.firstWhere((t) => t.id == 'cancel');
      expect(cancel.credit, isFalse);
      expect(cancel.date, DateTime(2026, 10, 2));
      expect(cancel.amount, 300);
      expect(repo.summary().refunds, 350);
      expect(repo.balanceOf(c), 300);
      // Both legacy refunds await the user's decision instead.
      expect(
        repo.legacyRefundsToReview.map((t) => t.id),
        unorderedEquals(['cancel', 'extra']),
      );
      expect(store.dataSchema, LocalStore.currentDataSchema);
      expect(backup()['dataSchema'], LocalStore.currentDataSchema);

      // The user decides: this one really was a debt cancellation.
      // Saving it from the edit page applies the change and clears it
      // from the review list.
      await repo.updateTxn(cancel.copyWith(credit: true));
      expect(repo.legacyRefundsToReview.map((t) => t.id), ['extra']);
      expect(repo.balanceOf(c), 0);
      expect(repo.summary().refunds, 50);
    });
  });

  group('M4 amount parser', () {
    test('dot-grouped thousands are thousands', () {
      expect(tryParseAmount('350.000'), 350000);
      expect(tryParseAmount('1.250.000'), 1250000);
      expect(tryParseAmount('0.500'), 0.5);
      expect(tryParseAmount('0,500'), 0.5);
      expect(tryParseAmount('20.5'), 20.5);
      expect(tryParseAmount('۳۵۰٫۰۰۰'), 350);
      expect(tryParseAmount('1.2.3'), isNull);
    });

    test('GB quantities are decimals, never thousands groups', () {
      expect(tryParseDecimalQuantity('1.500'), 1.5);
      expect(tryParseDecimalQuantity('1,500'), 1.5);
      expect(tryParseDecimalQuantity('42.5'), 42.5);
      expect(tryParseDecimalQuantity('۵۰'), 50);
      expect(tryParseDecimalQuantity('۱٫۵'), 1.5);
      expect(tryParseDecimalQuantity('1.250.000'), isNull);
      expect(tryParseDecimalQuantity('1,500,000'), isNull);
      expect(tryParseDecimalQuantity(''), isNull);
    });
  });

  group('M5 deleting a contact', () {
    test('keeps money rows by default and counts every scope', () async {
      final c = await repo.addCustomer(name: 'Gone');
      await repo.addPayment(
        customer: c,
        amount: 500,
        currencyCode: 'IRT',
        date: J.today,
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.expense,
          amount: 70,
          currency: 'IRT',
          scope: TxnScope.personal,
          date: J.today,
          customerId: c.id,
        ),
      );
      expect(repo.txnsOfCustomer(c.id), hasLength(1));
      final impact = repo.customerDeletionImpact(c.id);
      expect(impact.transactions, 2);
      expect(impact.cashTransactions, 2);

      final cashBefore = repo.cashBalance;
      await repo.deleteCustomer(c.id);
      expect(repo.customers, isEmpty);
      expect(repo.transactions, hasLength(2));
      expect(repo.transactions.every((t) => t.customerId == null), isTrue);
      expect(repo.cashBalance, cashBefore);
    });
  });

  group('M6 archived contacts still count', () {
    test('an archived debtor stays in receivables', () async {
      final c = await repo.addCustomer(name: 'Archived', openingBalance: 2e6);
      await repo.updateCustomer(c.copyWith(archived: true));
      expect(repo.totals.receivable, 2e6);
      expect(repo.debtorsList().single.key.id, c.id);
      expect(Ledger.totals(repo.customers, const []).receivable, 2e6);
    });
  });

  group('M7 unknown currencies', () {
    test('a write in an undefined currency is refused', () async {
      expect(
        () => repo.addTxn(
          Txn(
            id: 'x',
            kind: TxnKind.expense,
            amount: 100,
            currency: 'GBP',
            date: J.today,
            createdAt: DateTime.now(),
          ),
        ),
        throwsArgumentError,
      );
      expect(repo.transactions, isEmpty);
      expect(Money.def('GBP').symbol, 'GBP');
      expect(repo.settings.currencyOrNull('GBP'), isNull);
    });
  });

  group('L2/L3 small fixes', () {
    test('day plans end on the calendar day', () {
      const plan = Plan(
        id: 'p',
        name: '30 days',
        durationValue: 30,
        durationUnit: PlanDurationUnit.day,
      );
      final start = DateTime(2026, 3, 1);
      final end = plan.endFrom(start);
      expect(J.dateOnly(end), DateTime(2026, 3, 30));
      expect(plan.calendarDaysFrom(start), 30);
    });

    test('small foreign balances keep their chip', () {
      final c = Customer(id: 'c', name: 'c', createdAt: DateTime(2026));
      final txns = [
        Txn(
          id: 't',
          kind: TxnKind.income,
          amount: 0.4,
          currency: 'USD',
          rateToBase: 130000,
          credit: true,
          customerId: 'c',
          date: DateTime(2026),
          createdAt: DateTime(2026),
        ),
      ];
      expect(Ledger.customerCurrencyTotals(c, txns), {'USD': 0.4});
    });
  });

  group('L6 restore keeps device-local settings', () {
    test('notification sound survives a restore', () async {
      await repo.updateSettings(
        repo.settings.copyWith(
          notificationSoundUri: 'content://sound/1',
          notificationSoundName: 'Bell',
        ),
      );
      await repo.importData(backup());
      expect(repo.settings.notificationSoundUri, 'content://sound/1');
      expect(repo.settings.notificationSoundName, 'Bell');
    });
  });
}
