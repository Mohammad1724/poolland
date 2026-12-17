import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Balance correction (TxnKind.adjustment): moves a customer balance
/// and nothing else — no income, expense, sale, refund, receipt, or
/// cash may change because a wrong balance was fixed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 17);

  var seq = 0;
  Txn txn({
    required TxnKind kind,
    required double amount,
    String? customerId = 'c1',
    String? categoryId,
    bool credit = false,
  }) => Txn(
    id: 't${seq++}',
    kind: kind,
    amount: amount,
    date: now,
    categoryId: categoryId,
    customerId: customerId,
    credit: credit,
    createdAt: now,
  );

  Txn adjustment(double amount, {required bool credit}) => txn(
    kind: TxnKind.adjustment,
    amount: amount,
    credit: credit,
  );

  group('Ledger adjustment semantics', () {
    test('direction, cash, and predicates', () {
      final up = adjustment(720000, credit: true);
      final down = adjustment(720000, credit: false);

      expect(Ledger.balanceEffect(up), 720000);
      expect(Ledger.balanceEffect(down), -720000);
      expect(up.cashDirection, 0);
      expect(down.cashDirection, 0);
      expect(up.isCash, isFalse);
      for (final t in [up, down]) {
        expect(Ledger.isRecognizedIncome(t), isFalse);
        expect(Ledger.isRecordedExpense(t), isFalse);
        expect(Ledger.isChartedExpense(t), isFalse);
        expect(Ledger.cashEffect(t), 0);
        expect(t.kind.isProfitKind, isFalse);
      }
    });

    test('customer balance and per-currency totals follow direction', () {
      final c = Customer(
        id: 'c1',
        name: 'Alex',
        openingBalance: 720000,
        createdAt: now,
      );
      final settle = adjustment(720000, credit: false);
      expect(Ledger.customerBalance(c, [settle]), 0);
      expect(Ledger.customerCurrencyTotals(c, [settle]), isEmpty);

      final creditor = adjustment(820000, credit: false);
      expect(Ledger.customerBalance(c, [creditor]), -100000);
      expect(Ledger.customerCurrencyTotals(c, [creditor]), {
        'IRT': -100000.0,
      });

      final raise = adjustment(280000, credit: true);
      expect(Ledger.customerBalance(c, [raise]), 1000000);
      expect(Ledger.customerCurrencyTotals(c, [raise]), {'IRT': 1000000.0});
    });

    test('no aggregation path counts an adjustment', () {
      const categories = [
        Category(id: 'sales', name: 'Sales', kind: TxnKind.income),
        Category(id: 'server', name: 'Server', kind: TxnKind.expense),
      ];
      final base = [
        txn(
          kind: TxnKind.income,
          amount: 500000,
          categoryId: 'sales',
        ),
        txn(
          kind: TxnKind.income,
          amount: 300000,
          categoryId: 'sales',
          credit: true,
        ),
        txn(kind: TxnKind.receive, amount: 100000),
        txn(
          kind: TxnKind.expense,
          amount: 200000,
          categoryId: 'server',
          customerId: null,
        ),
        txn(kind: TxnKind.refund, amount: 50000),
      ];
      final withAdjustments = [
        ...base,
        adjustment(720000, credit: false),
        adjustment(180000, credit: true),
      ];
      final customer = Customer(id: 'c1', name: 'Alex', createdAt: now);

      final before = Ledger.summarize(base);
      final after = Ledger.summarize(withAdjustments);
      expect(after.income, before.income);
      expect(after.sales, before.sales);
      expect(after.expense, before.expense);
      expect(after.refunds, before.refunds);
      expect(after.creditRefunds, before.creditRefunds);
      expect(after.received, before.received);
      expect(after.payablePayments, before.payablePayments);
      expect(after.incomeCash, before.incomeCash);
      expect(after.expenseCash, before.expenseCash);
      expect(after.profit, before.profit);
      expect(after.netCash, before.netCash);
      // The rows themselves are real entries and stay counted.
      expect(after.txnCount, before.txnCount + 2);

      for (final kind in [TxnKind.income, TxnKind.expense, null]) {
        expect(
          Ledger.byCategory(withAdjustments, categories, kind: kind),
          Ledger.byCategory(base, categories, kind: kind),
          reason: 'byCategory kind=$kind',
        );
      }
      expect(
        Ledger.byCategory(
          withAdjustments,
          categories,
          kind: TxnKind.adjustment,
        ),
        isEmpty,
      );
      expect(
        Ledger.byCurrency(withAdjustments),
        Ledger.byCurrency(base),
      );
      expect(
        Ledger.dailySeries(withAdjustments, endDay: now).map(
          (p) => (p.income, p.expense),
        ),
        Ledger.dailySeries(base, endDay: now).map(
          (p) => (p.income, p.expense),
        ),
      );
      expect(
        Ledger.weeklySeries(withAdjustments, endDay: now).map(
          (p) => (p.income, p.expense),
        ),
        Ledger.weeklySeries(base, endDay: now).map(
          (p) => (p.income, p.expense),
        ),
      );
      expect(
        Ledger.monthlySeries(withAdjustments, endMonth: now).map(
          (p) => (p.income, p.expense),
        ),
        Ledger.monthlySeries(base, endMonth: now).map(
          (p) => (p.income, p.expense),
        ),
      );
      expect(
        Ledger.topCustomers(
          [customer],
          withAdjustments,
        ).map((e) => (e.key.id, e.value)),
        Ledger.topCustomers([customer], base).map((e) => (e.key.id, e.value)),
      );
      expect(
        Ledger.spentIn(withAdjustments, 'server', categories: categories),
        Ledger.spentIn(base, 'server', categories: categories),
      );
    });
  });

  group('Repository adjustCustomerBalance', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_adjust');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
    });

    tearDown(() async {
      await store.close();
      await tmp.delete(recursive: true);
    });

    test('720k debtor settles without touching profit or cash', () async {
      final customer = await repo.addCustomer(
        name: 'Wrong Balance',
        openingBalance: 720000,
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.income,
          amount: 500000,
          currency: 'IRT',
          date: J.today,
          categoryId: repo.defaultIncomeCategoryId,
        ),
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.expense,
          amount: 200000,
          currency: 'IRT',
          date: J.today,
          categoryId: repo.defaultExpenseCategoryId,
        ),
      );
      final summaryBefore = repo.summary(scope: TxnScope.business);
      final byCategoryBefore = repo.byCategory(scope: TxnScope.business);
      final cashBefore = repo.cashBalance;
      expect(summaryBefore.profit, 300000);
      expect(summaryBefore.netCash, 300000);
      expect(cashBefore, 300000);
      expect(repo.balanceOf(customer), 720000);

      final txn = await repo.adjustCustomerBalance(customer, 0);

      expect(txn, isNotNull);
      expect(txn!.kind, TxnKind.adjustment);
      expect(txn.amount, 720000);
      expect(txn.credit, isFalse);
      expect(txn.scope, TxnScope.business);
      expect(txn.categoryId, isNull);
      expect(txn.customerId, customer.id);
      expect(txn.note, 'Balance adjustment');
      expect(repo.balanceOf(customer), 0);

      final summaryAfter = repo.summary(scope: TxnScope.business);
      expect(summaryAfter.income, summaryBefore.income);
      expect(summaryAfter.sales, summaryBefore.sales);
      expect(summaryAfter.expense, summaryBefore.expense);
      expect(summaryAfter.received, summaryBefore.received);
      expect(summaryAfter.refunds, summaryBefore.refunds);
      expect(summaryAfter.profit, 300000);
      expect(summaryAfter.netCash, 300000);
      expect(summaryAfter.txnCount, summaryBefore.txnCount + 1);
      expect(repo.byCategory(scope: TxnScope.business), byCategoryBefore);
      expect(repo.cashBalance, 300000);
    });

    test('creditor, increase, user note, and no-op', () async {
      final customer = await repo.addCustomer(
        name: 'Swing',
        openingBalance: 720000,
      );

      final toCreditor = await repo.adjustCustomerBalance(
        customer,
        -100000,
        note: 'اشتباه ثبت شده بود',
      );
      expect(toCreditor!.amount, 820000);
      expect(toCreditor.credit, isFalse);
      expect(toCreditor.note, 'Balance adjustment: اشتباه ثبت شده بود');
      expect(repo.balanceOf(customer), -100000);

      final increase = await repo.adjustCustomerBalance(customer, 300000);
      expect(increase!.amount, 400000);
      expect(increase.credit, isTrue);
      expect(repo.balanceOf(customer), 300000);

      final count = repo.transactions.length;
      expect(await repo.adjustCustomerBalance(customer, 300000), isNull);
      expect(await repo.adjustCustomerBalance(customer, double.nan), isNull);
      expect(repo.transactions.length, count);
      expect(repo.balanceOf(customer), 300000);
    });

    test('deleting the adjustment restores the old balance', () async {
      final customer = await repo.addCustomer(
        name: 'Undo Me',
        openingBalance: 720000,
      );
      final txn = await repo.adjustCustomerBalance(customer, 0);
      expect(repo.balanceOf(customer), 0);

      await repo.deleteTxn(txn!.id);
      expect(repo.balanceOf(customer), 720000);
    });

    test('adjustments are not repeat presets', () async {
      final customer = await repo.addCustomer(
        name: 'Preset',
        openingBalance: 720000,
      );
      await repo.adjustCustomerBalance(customer, 0);
      expect(
        repo.recentDistinctTxns(10).where(
          (t) => t.kind == TxnKind.adjustment,
        ),
        isEmpty,
      );
    });
  });
}
