import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/csv_export.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';
import 'package:poolland/data/ledger.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/pdf_service.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Stage 2 of the polish plan: cash-basis profit, CSV/PDF export
/// correctness, SMS twin closure, and partial-payment renewals.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CSV export', () {
    test('amounts are plain numbers a spreadsheet can sum', () {
      expect(CsvExport.plainAmount(1500000), '1500000');
      expect(CsvExport.plainAmount(10.5, decimals: 2), '10.50');
      expect(CsvExport.plainAmount(-250000), '-250000');
      expect(CsvExport.plainAmount(-0.001, decimals: 2), '0.00');
      expect(CsvExport.plainRate(130000), '130000');
      expect(CsvExport.plainRate(0.0000077), '0.0000077');
    });

    test('formula injection is neutralized, numbers stay numeric', () {
      final csv = CsvExport.fromRows([
        ['Name', 'Balance', 'Note'],
        ['=cmd|calc', '-250000', '+989121234567'],
        ['@SUM(A1:A9)', '1500000', '  =2+2'],
        ['-not-a-number', '10.50', '\t=HYPERLINK("x")'],
        ['Normal, with comma', '0', 'say "hi"'],
      ]);
      expect(csv, contains("'=cmd|calc,-250000,'+989121234567"));
      expect(csv, contains("'@SUM(A1:A9),1500000,'  =2+2"));
      expect(
        csv,
        contains("'-not-a-number,10.50,\"'\t=HYPERLINK(\"\"x\"\")\""),
      );
      expect(csv, contains('"Normal, with comma",0,"say ""hi"""'));
    });

    test('file names are safe and say what they cover', () {
      final from = J.toDate(1405, 9, 1);
      final to = J.toDate(1405, 9, 30);
      expect(
        CsvExport.transactionsFileName(from: from, to: to, scope: 'business'),
        'transactions-1405-09-01_1405-09-30-business.csv',
      );
      expect(
        CsvExport.reportFileName(from: from, to: to, scope: 'all'),
        'report-1405-09-01_1405-09-30-all.pdf',
      );
      expect(CsvExport.customersFileName(on: to), 'customers-1405-09-30.csv');
      expect(CsvExport.safeFileComponent('a/b\\c:d'), 'a-b-c-d');
      expect(CsvExport.safeFileComponent('///'), 'customer');
    });
  });

  group('PDF money formatting', () {
    test('foreign currency keeps its decimals', () {
      expect(PdfService.formatMoney(10.5, decimals: 2), '10.50');
      expect(PdfService.formatMoney(10.567, decimals: 2), '10.57');
      expect(PdfService.formatMoney(1500000, decimals: 0), '1,500,000');
      expect(PdfService.formatMoney(10.5, decimals: 2, persian: true), '۱۰٫۵۰');
    });
  });

  group('Ledger cash basis', () {
    Txn txn(TxnKind kind, double amount, {bool credit = false}) => Txn(
      id: '$kind-$amount-$credit',
      kind: kind,
      amount: amount,
      date: DateTime(2026, 12, 13),
      customerId: 'c1',
      credit: credit,
      createdAt: DateTime(2026, 12, 13),
    );

    test('receivables and payables stay out of profit until cash moves', () {
      final s = Ledger.summarize([
        txn(TxnKind.income, 500000, credit: true), // receivable
        txn(TxnKind.expense, 200000, credit: true), // payable
        txn(TxnKind.income, 100000), // cash sale
        txn(TxnKind.expense, 30000), // cash expense
      ]);
      expect(s.sales, 600000);
      expect(s.expense, 230000);
      expect(s.income, 100000);
      expect(s.expensePaid, 30000);
      expect(s.profit, 70000);
    });

    test('byCurrency is signed net cash, not a raw amount sum', () {
      final map = Ledger.byCurrency([
        txn(TxnKind.income, 100),
        txn(TxnKind.refund, 30),
        txn(TxnKind.income, 500, credit: true),
      ]);
      expect(map, {'IRT': 70.0});
    });

    test('top customers are net of refunds', () {
      final c = Customer(id: 'c1', name: 'A', createdAt: DateTime(2026));
      final top = Ledger.topCustomers(
        [c],
        [
          txn(TxnKind.income, 500000, credit: true),
          txn(TxnKind.refund, 500000, credit: true),
        ],
      );
      expect(top, isEmpty);
    });

    test('cash direction depends on the transaction, not just the kind', () {
      expect(txn(TxnKind.income, 1).cashDirection, 1);
      expect(txn(TxnKind.income, 1, credit: true).cashDirection, 0);
      expect(txn(TxnKind.expense, 1).cashDirection, -1);
      expect(txn(TxnKind.expense, 1, credit: true).cashDirection, 0);
      expect(txn(TxnKind.refund, 1).cashDirection, -1);
      expect(txn(TxnKind.refund, 1, credit: true).cashDirection, 0);
      expect(txn(TxnKind.receive, 1).cashDirection, 1);
      expect(txn(TxnKind.payablePayment, 1).cashDirection, -1);
    });
  });

  group('Repository stage 2', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_stage2');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
    });

    tearDown(() async {
      await repo.flushSmsDuplicates();
      await store.close();
      await tmp.delete(recursive: true);
    });

    ParsedSms sms(
      String id,
      String body, {
      String address = 'BANKMELAT',
      DateTime? date,
    }) => SmsParser.parse(
      SmsMessage(id: id, address: address, body: body, date: date ?? J.today),
    );

    test('cash balance excludes future-dated and personal entries', () async {
      await repo.updateSettings(repo.settings.copyWith(openingCash: 1000000));
      final today = J.today;
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.income,
          amount: 200000,
          currency: 'IRT',
          date: today,
        ),
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.income,
          amount: 500000,
          currency: 'IRT',
          date: J.addDays(today, 10),
        ),
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.expense,
          amount: 70000,
          currency: 'IRT',
          date: J.addDays(today, 3),
        ),
      );
      await repo.addTxn(
        repo.buildTxn(
          kind: TxnKind.expense,
          amount: 40000,
          currency: 'IRT',
          date: today,
          scope: TxnScope.personal,
        ),
      );

      expect(repo.cashBalance, 1200000);
      expect(repo.futureNetCash, 430000);
      expect(repo.personalNetCashToDate, -40000);
    });

    test('partial SMS renewal keeps the unpaid remainder as debt', () async {
      final customer = await repo.addCustomer(name: 'Partial payer');
      final first = await repo.sellSubscription(
        customer: customer,
        title: 'One month VPN',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 300000,
      );
      expect(repo.balanceOf(repo.customerById(customer.id)!), 0);

      final payment = sms('partial-renew', 'واریز مبلغ 120,000 تومان');
      await repo.approveSms(
        payment,
        customer: customer,
        kind: TxnKind.income,
        amount: 120000,
        scope: TxnScope.business,
        renewSubscriptionTarget: first,
      );

      expect(repo.subsOfCustomer(customer.id), hasLength(2));
      expect(
        repo.balanceOf(repo.customerById(customer.id)!),
        180000,
        reason: '300,000 price − 120,000 received stays as debt',
      );
      final summary = repo.summary(scope: TxnScope.business);
      expect(summary.sales, 600000);
      expect(summary.income, 420000);
    });

    test('SMS overpayment on a new plan stays as customer credit', () async {
      final customer = await repo.addCustomer(name: 'Overpayer');
      final plan = repo.activePlans.first;
      final paid = plan.price + 50000;
      final payment = sms('overpay-plan', 'واریز مبلغ ${paid.toInt()} تومان');
      await repo.approveSms(
        payment,
        customer: customer,
        kind: TxnKind.income,
        amount: paid,
        scope: TxnScope.business,
        newPlanTarget: plan,
      );

      expect(repo.subsOfCustomer(customer.id), hasLength(1));
      expect(repo.subsOfCustomer(customer.id).single.amount, plan.price);
      expect(repo.balanceOf(repo.customerById(customer.id)!), -50000);
    });

    test('approving one twin sets the queued twin aside for good', () async {
      // Twins must share proof of being one event: here the bank's
      // reference number (finding 1 of the SMS review).
      final at = DateTime(2026, 12, 13, 12);
      final first = sms(
        'twin-a',
        'واریز مبلغ 100,000 تومان پیگیری 778899',
        date: at,
      );
      final twin = sms(
        'twin-b',
        'بانک ملت واریز مبلغ 100,000 تومان کارت 6104********1234 پیگیری 778899',
        date: at.add(const Duration(seconds: 40)),
      );
      expect(first.isTransaction, isTrue);
      expect(twin.isTransaction, isTrue);
      expect(AppRepository.isTwinSms(first, twin), isTrue);
      repo.smsSuggestions = [first, twin];

      await repo.approveSms(first, scope: TxnScope.business);

      expect(repo.smsSuggestions, isEmpty);
      expect(repo.transactions, hasLength(1));
      expect(store.loadSmsState()[twin.key], 'duplicate');
      expect(
        repo.smsHistory.where((e) => e.wasDuplicate).single.key,
        twin.key,
        reason: 'the set-aside duplicate stays visible in the history',
      );

      // A later sync must not resurrect the twin as a second payment.
      final added = repo.importInboxSms([
        SmsMessage(
          id: 'twin-b',
          address: 'BANKMELAT',
          body:
              'بانک ملت واریز مبلغ 100,000 تومان کارت 6104********1234 پیگیری 778899',
          date: at.add(const Duration(seconds: 40)),
        ),
        SmsMessage(
          id: 'twin-c',
          address: 'BANKMELAT',
          body: 'واریز مبلغ 100,000 تومان مانده 500,000 تومان پیگیری 778899',
          date: at.add(const Duration(minutes: 1)),
        ),
      ]);
      expect(added, 0);
      expect(repo.smsSuggestions, isEmpty);
    });

    test('a twin arriving after approval is not queued', () async {
      final at = DateTime(2026, 12, 13, 12);
      final first = sms(
        'late-a',
        'واریز مبلغ 100,000 تومان مانده 900,000 تومان',
        date: at,
      );
      repo.smsSuggestions = [first];
      await repo.approveSms(first, scope: TxnScope.business);
      expect(repo.smsSuggestions, isEmpty);

      final added = repo.importInboxSms([
        SmsMessage(
          id: 'late-b',
          address: 'BANKMELAT',
          body: 'بانک ملت واریز مبلغ 100,000 تومان مانده 900,000 تومان',
          date: at.add(const Duration(minutes: 1)),
        ),
      ]);
      expect(added, 0, reason: 'twin of an approved message');
      expect(repo.smsSuggestions, isEmpty);
      expect(repo.transactions, hasLength(1));
      // Not silently deleted: set aside as a duplicate the user can
      // restore if it was a payment of its own.
      expect(
        repo.smsHistory.where((e) => e.wasDuplicate),
        hasLength(1),
        reason: 'the set-aside twin stays visible in the history',
      );
    });

    test('rejecting one twin rejects the other', () async {
      final at = DateTime(2026, 12, 13, 12);
      final first = sms(
        'rej-a',
        'واریز مبلغ 100,000 تومان پیگیری 4455',
        date: at,
      );
      final twin = sms(
        'rej-b',
        'بانک ملت واریز مبلغ 100,000 تومان پیگیری 4455',
        date: at.add(const Duration(seconds: 30)),
      );
      repo.smsSuggestions = [first, twin];

      await repo.rejectSms(first);

      expect(repo.smsSuggestions, isEmpty);
      expect(store.loadSmsState()[twin.key], 'duplicate');
    });

    test('twin key is exact about amount and currency', () {
      ParsedSms make(String id, double amount, String currency) => ParsedSms(
        message: SmsMessage(
          id: id,
          address: 'BLU-BANK',
          body: 'body-$id پیگیری 555111',
          date: DateTime(2026, 12, 13, 12),
        ),
        bankName: 'Blu',
        amount: amount,
        currency: currency,
        direction: SmsDirection.withdraw,
      );
      expect(
        AppRepository.isTwinSms(
          make('a', 10.40, 'USD'),
          make('b', 10.60, 'USD'),
        ),
        isFalse,
      );
      expect(
        AppRepository.isTwinSms(make('a', 100, 'USD'), make('b', 100, 'EUR')),
        isFalse,
      );
      expect(
        AppRepository.isTwinSms(make('a', 100, 'USD'), make('b', 100, 'USD')),
        isTrue,
      );
    });
  });
}
