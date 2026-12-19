import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/app_lock.dart';
import 'package:poolland/core/backup_crypto.dart';
import 'package:poolland/core/jalali_utils.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';
import 'package:poolland/core/window_security.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Stage-1 data safety: encrypted backups, validated/atomic restore,
/// idempotent sale + SMS approval, currency-in-use guard, PIN throttle,
/// and the Android backup/screenshot opt-outs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BackupCrypto', () {
    final backup = <String, dynamic>{
      'app': 'vpn_ledger',
      'schema': 1,
      'customers': [
        {'id': 'c1', 'name': 'Secret Customer', 'createdAt': 1700000000000},
      ],
      'transactions': [
        {'id': 't1', 'amount': 987654},
      ],
    };

    test('round-trips and leaks no plaintext', () {
      final envelope = BackupCrypto.encrypt(
        backup,
        'correct horse battery',
        kdfIterations: BackupCrypto.minIterations,
      );
      expect(BackupCrypto.isEncrypted(envelope), isTrue);
      final serialized = jsonEncode(envelope);
      expect(serialized, isNot(contains('Secret Customer')));
      expect(serialized, isNot(contains('987654')));
      expect(serialized, isNot(contains('customers')));

      final restored = BackupCrypto.decrypt(envelope, 'correct horse battery');
      expect(restored, backup);
    });

    test('wrong passphrase and tampering are rejected identically', () {
      final envelope = BackupCrypto.encrypt(
        backup,
        'correct horse battery',
        kdfIterations: BackupCrypto.minIterations,
      );
      expect(
        () => BackupCrypto.decrypt(envelope, 'wrong passphrase'),
        throwsFormatException,
      );

      final tamperedCipher = Map<String, dynamic>.from(envelope);
      final cipher = base64.decode(tamperedCipher['ciphertext'] as String);
      cipher[0] ^= 0xff;
      tamperedCipher['ciphertext'] = base64.encode(cipher);
      expect(
        () => BackupCrypto.decrypt(tamperedCipher, 'correct horse battery'),
        throwsFormatException,
      );

      final tamperedTag = Map<String, dynamic>.from(envelope);
      final tag = base64.decode(tamperedTag['tag'] as String);
      tag[0] ^= 0xff;
      tamperedTag['tag'] = base64.encode(tag);
      expect(
        () => BackupCrypto.decrypt(tamperedTag, 'correct horse battery'),
        throwsFormatException,
      );
    });

    test('short passphrases and hostile KDF parameters are refused', () {
      expect(() => BackupCrypto.encrypt(backup, 'short'), throwsArgumentError);
      final envelope = BackupCrypto.encrypt(
        backup,
        'correct horse battery',
        kdfIterations: BackupCrypto.minIterations,
      );
      final hostile = jsonDecode(jsonEncode(envelope)) as Map<String, dynamic>;
      (hostile['kdf'] as Map)['iterations'] = 999999999;
      expect(
        () => BackupCrypto.decrypt(hostile, 'correct horse battery'),
        throwsFormatException,
        reason: 'a hostile file must not hang the restore in the KDF',
      );
    });

    test('same backup encrypts differently every time', () {
      final a = BackupCrypto.encrypt(
        backup,
        'correct horse battery',
        kdfIterations: BackupCrypto.minIterations,
      );
      final b = BackupCrypto.encrypt(
        backup,
        'correct horse battery',
        kdfIterations: BackupCrypto.minIterations,
      );
      expect(a['ciphertext'], isNot(b['ciphertext']));
    });
  });

  group('PIN lockout policy', () {
    test('free failures, then doubling lockout with a cap', () {
      expect(AppLock.lockoutFor(0), Duration.zero);
      expect(AppLock.lockoutFor(AppLock.maxFreeFailures - 1), Duration.zero);
      expect(
        AppLock.lockoutFor(AppLock.maxFreeFailures),
        const Duration(seconds: 30),
      );
      expect(
        AppLock.lockoutFor(AppLock.maxFreeFailures + 1),
        const Duration(minutes: 1),
      );
      expect(AppLock.lockoutFor(100), const Duration(minutes: 15));
    });
  });

  group('Android data-safety configuration', () {
    test('Auto Backup and device transfer are opted out', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android:allowBackup="false"'));
      expect(manifest, contains('android:fullBackupContent="false"'));
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );

      final rules = File(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      ).readAsStringSync();
      expect(rules, contains('<cloud-backup>'));
      expect(rules, contains('<device-transfer>'));
      for (final domain in [
        'root',
        'file',
        'database',
        'sharedpref',
        'external',
      ]) {
        expect(
          RegExp('<exclude domain="$domain"').allMatches(rules),
          hasLength(2),
          reason: '$domain excluded from cloud backup AND device transfer',
        );
      }
    });

    test('FLAG_SECURE follows the PIN lock, screenshots allowed when off',
        () {
      // The decision itself: secure exactly while the PIN lock is on.
      expect(WindowSecurity.shouldSecure(hasAppLock: true), isTrue);
      expect(WindowSecurity.shouldSecure(hasAppLock: false), isFalse);

      final activity = File(
        'android/app/src/main/kotlin/com/poolland/app/MainActivity.kt',
      ).readAsStringSync();
      // Both directions exist natively, driven over the channel…
      expect(activity, contains('poolland/window_security'));
      expect(activity, contains('window.setFlags'));
      expect(activity, contains('window.clearFlags'));
      // …the last reported state is persisted for onCreate, and a fresh
      // install fails closed until Dart reports the real lock state.
      expect(activity, contains('getBoolean(WINDOW_SECURITY_KEY, true)'));
      expect(activity, contains('putBoolean(WINDOW_SECURITY_KEY, secure)'));

      // Dart syncs from the repository lock state, on gate start and on
      // every settings change (PIN toggle, backup restore).
      final gate = File('lib/ui/lock/lock_screen.dart').readAsStringSync();
      expect(
        gate,
        contains('WindowSecurity.sync(hasAppLock: _repo.hasAppLock)'),
      );
      expect(gate, contains('_repo.addListener(_syncWindowSecurity)'));
    });
  });

  group('repository data safety', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('poolland_safety_test');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
    });

    tearDown(() async {
      await store.close();
      await tmp.delete(recursive: true);
    });

    Map<String, dynamic> freshBackup() =>
        jsonDecode(jsonEncode(repo.exportData())) as Map<String, dynamic>;

    Future<Customer> seedSale() async {
      final customer = await repo.addCustomer(name: 'Sara');
      await repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 100000,
      );
      return customer;
    }

    test('restore rejects a backup missing any core section', () async {
      final customer = await seedSale();
      for (final key in [
        'settings',
        'customers',
        'subscriptions',
        'transactions',
        'categories',
        'plans',
      ]) {
        final backup = freshBackup()..remove(key);
        await expectLater(
          repo.importData(backup),
          throwsFormatException,
          reason: 'missing "$key" must not silently empty that section',
        );
        expect(repo.customerById(customer.id)?.name, 'Sara');
        expect(repo.transactions, hasLength(2));
      }
    });

    test('legacy backup without newer sections still restores', () async {
      await seedSale();
      final backup = freshBackup()
        ..remove('smsRules')
        ..remove('budgets')
        ..remove('recurring')
        ..remove('quickExpenses')
        ..remove('schema');
      await repo.wipeAll();
      await repo.importData(backup);
      expect(repo.customers, hasLength(1));
      expect(repo.transactions, hasLength(2));
    });

    test('restore rejects corrupt amounts, rates, dates and enums', () async {
      await seedSale();

      Future<void> expectRejected(
        void Function(Map<String, dynamic>) corrupt,
        String reason,
      ) async {
        final backup = freshBackup();
        corrupt(backup);
        await expectLater(
          repo.importData(backup),
          throwsFormatException,
          reason: reason,
        );
        expect(repo.transactions, hasLength(2), reason: reason);
      }

      await expectRejected((b) {
        ((b['transactions'] as List).first as Map)['amount'] = -5;
      }, 'negative transaction amount');
      await expectRejected((b) {
        ((b['transactions'] as List).first as Map)['amount'] = 0;
      }, 'zero transaction amount');
      await expectRejected((b) {
        ((b['transactions'] as List).first as Map).remove('amount');
      }, 'missing transaction amount');
      await expectRejected((b) {
        ((b['transactions'] as List).first as Map)['rateToBase'] = 0;
      }, 'zero exchange rate');
      await expectRejected((b) {
        ((b['transactions'] as List).first as Map)['currency'] = 'XXX';
      }, 'unknown currency with no usable exchange rate');
      await expectRejected((b) {
        // Before 1900: corruption (dates since 1900 are legitimate).
        ((b['transactions'] as List).first as Map)['date'] = -3000000000000;
      }, 'implausible transaction date');
      await expectRejected((b) {
        ((b['transactions'] as List).first as Map)['kind'] = 'bogus';
      }, 'unknown transaction kind');
      await expectRejected((b) {
        final sub = (b['subscriptions'] as List).first as Map;
        sub['endDate'] = (sub['startDate'] as num) - 86400000;
      }, 'subscription ends before it starts');
      await expectRejected((b) {
        ((b['subscriptions'] as List).first as Map)['dataLimitGb'] = -50;
      }, 'negative subscription data volume');
      await expectRejected((b) {
        ((b['subscriptions'] as List).first as Map)['usedGb'] = 10;
      }, 'used volume without a total volume');
      await expectRejected((b) {
        ((b['plans'] as List).first as Map)['dataLimitGb'] = 0;
      }, 'zero plan data volume');
      await expectRejected((b) {
        final currencies = (b['settings'] as Map)['currencies'] as List;
        (currencies.firstWhere((c) => (c as Map)['code'] == 'USD')
                as Map)['rateToBase'] =
            -1;
      }, 'negative currency rate');
      await expectRejected((b) {
        (b['settings'] as Map)['baseCurrency'] = 'ZZZ';
      }, 'base currency missing from currency table');
    });

    test('restore rejects a subscription without its customer', () async {
      await seedSale();
      final backup = freshBackup();
      ((backup['subscriptions'] as List).first as Map)['customerId'] = 'ghost';
      await expectLater(repo.importData(backup), throwsFormatException);
      expect(repo.customers, hasLength(1));
    });

    test('restore repairs optional dangling references', () async {
      await seedSale();
      final backup = freshBackup();
      final txns = backup['transactions'] as List;
      (txns[0] as Map)['customerId'] = 'ghost';
      (txns[1] as Map)['categoryId'] = 'ghost';
      (txns[1] as Map)['subscriptionId'] = 'ghost';
      ((backup['subscriptions'] as List).first as Map)['planId'] = 'ghost';
      (backup['budgets'] as List).add({
        'id': 'b1',
        'categoryId': 'ghost',
        'limit': 1000,
        'scope': 'personal',
        'enabled': true,
      });
      (backup['recurring'] as List).add(
        RecurringRule(
          id: 'r1',
          title: 'Rent',
          amount: 10,
          categoryId: 'ghost',
          customerId: 'ghost',
          startDate: DateTime(2026, 1, 1),
        ).toMap(),
      );
      ((backup['categories'] as List).first as Map)['parentId'] = 'ghost';
      final quick = backup['quickExpenses'] as List;
      if (quick.isNotEmpty) (quick.first as Map)['categoryId'] = 'ghost';

      final report = await repo.importData(backup);
      expect(report.hadRepairs, isTrue);
      expect(
        report.repairs.keys,
        containsAll([
          'Transaction unlinked from a missing contact',
          'Transaction unlinked from a missing category',
          'Transaction unlinked from a missing subscription',
          'Subscription unlinked from a missing plan',
          'Budget on a missing category removed',
          'Recurring rule unlinked from a missing category',
          'Recurring rule unlinked from a missing contact',
          'Subcategory moved to the top level',
        ]),
      );
      expect(repo.transactions, hasLength(2));
      expect(repo.budgets, isEmpty);
      expect(repo.recurringRules.single.categoryId, isNull);
      expect(repo.recurringRules.single.customerId, isNull);
      expect(repo.subscriptions.single.planId, isNull);
      expect(
        repo.transactions.where((t) => t.customerId == 'ghost'),
        isEmpty,
      );
      // And the repaired ledger exports a backup that restores cleanly.
      final again = await repo.importData(freshBackup());
      expect(again.hadRepairs, isFalse);
    });

    test('restore re-adds a currency removed after records used it', () async {
      await seedSale();
      final backup = freshBackup();
      final t = (backup['transactions'] as List).first as Map;
      t['currency'] = 'EUR';
      t['rateToBase'] = 150000;
      final settings = backup['settings'] as Map;
      settings['currencies'] = (settings['currencies'] as List)
          .where((c) => (c as Map)['code'] != 'EUR')
          .toList();
      final report = await repo.importData(backup);
      expect(
        report.repairs['Missing currency re-added (check its rate)'],
        1,
      );
      expect(repo.settings.currencyOrNull('EUR')?.rateToBase, 150000);
    });

    test('encrypted backup restores end to end', () async {
      final customer = await seedSale();
      final envelope = BackupCrypto.encrypt(
        repo.exportData(),
        'a strong passphrase',
        kdfIterations: BackupCrypto.minIterations,
      );
      await repo.wipeAll();
      expect(repo.customers, isEmpty);
      final plain = BackupCrypto.decrypt(envelope, 'a strong passphrase');
      await repo.importData(plain);
      expect(repo.customerById(customer.id)?.name, 'Sara');
      expect(repo.balanceOf(repo.customerById(customer.id)!), 200000);
    });

    test(
      'restore preserves SMS anti-duplicate and clears stale queue',
      () async {
        await seedSale();
        final sms = SmsParser.parse(
          SmsMessage(
            id: 'restore-sms',
            address: 'BANKMELAT',
            body: 'واریز مبلغ 100,000 تومان',
            date: J.today,
          ),
        );
        repo.smsSuggestions = [sms];
        await repo.approveSms(sms, scope: TxnScope.personal);
        final txnCount = repo.transactions.length;

        // A second, still-queued suggestion is stale after restore.
        final queued = SmsParser.parse(
          SmsMessage(
            id: 'queued-sms',
            address: 'BANKMELAT',
            body: 'واریز مبلغ 50,000 تومان',
            date: J.today,
          ),
        );
        repo.smsSuggestions = [queued];

        await repo.importData(freshBackup());

        expect(repo.smsSuggestions, isEmpty, reason: 'stale queue cleared');
        expect(
          store.loadSmsState(),
          containsPair(sms.key, 'approved'),
          reason: 'anti-duplicate state survives restore',
        );
        // The approved message must not come back through inbox sync…
        expect(repo.importInboxSms([sms.message]), 0);
        // …and approving it again must not double-record.
        await repo.approveSms(sms, scope: TxnScope.personal);
        expect(repo.transactions, hasLength(txnCount));
      },
    );

    test('sale with an operation id is idempotent', () async {
      final customer = await repo.addCustomer(name: 'Reza');
      Future<Subscription> sell() => repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 300000,
        operationId: 'form-1',
      );

      final first = await sell();
      final second = await sell();
      expect(second.id, first.id);
      expect(repo.subscriptions, hasLength(1));
      expect(repo.transactions, hasLength(2));
      expect(repo.balanceOf(repo.customerById(customer.id)!), 0);

      // Concurrent double-tap joins the same write.
      final results = await Future.wait([
        repo.sellSubscription(
          customer: customer,
          title: 'One month',
          price: 300000,
          currencyCode: 'IRT',
          start: J.today,
          end: J.addDays(J.today, 30),
          received: 300000,
          operationId: 'form-2',
        ),
        repo.sellSubscription(
          customer: customer,
          title: 'One month',
          price: 300000,
          currencyCode: 'IRT',
          start: J.today,
          end: J.addDays(J.today, 30),
          received: 300000,
          operationId: 'form-2',
        ),
      ]);
      expect(results[0].id, results[1].id);
      expect(repo.subscriptions, hasLength(2));
      expect(repo.transactions, hasLength(4));
    });

    test('SMS approval is idempotent, including renewal', () async {
      final customer = await repo.addCustomer(name: 'Settled');
      final firstSub = await repo.sellSubscription(
        customer: customer,
        title: 'One month',
        price: 300000,
        currencyCode: 'IRT',
        start: J.today,
        end: J.addDays(J.today, 30),
        received: 300000,
      );
      final sms = SmsParser.parse(
        SmsMessage(
          id: 'idem-sms',
          address: 'BANKMELAT',
          body: 'واریز مبلغ 300,000 تومان',
          date: J.today,
        ),
      );

      Future<Txn?> approve() => repo.approveSms(
        sms,
        customer: customer,
        kind: TxnKind.income,
        amount: 300000,
        scope: TxnScope.business,
        renewSubscriptionTarget: firstSub,
      );

      final first = await approve();
      final second = await approve();
      expect(second?.id, first?.id);
      expect(repo.subsOfCustomer(customer.id), hasLength(2));
      expect(repo.balanceOf(repo.customerById(customer.id)!), 0);

      // Plain (non-subscription) approval, concurrently and repeated.
      final plain = SmsParser.parse(
        SmsMessage(
          id: 'idem-plain',
          address: 'BANKMELAT',
          body: 'برداشت مبلغ 40,000 تومان',
          date: J.today,
        ),
      );
      final before = repo.transactions.length;
      final both = await Future.wait([
        repo.approveSms(plain, scope: TxnScope.personal),
        repo.approveSms(plain, scope: TxnScope.personal),
      ]);
      expect(both[0]?.id, both[1]?.id);
      await repo.approveSms(plain, scope: TxnScope.personal);
      expect(repo.transactions, hasLength(before + 1));
    });

    test('in-use currency cannot be removed; unused can', () async {
      // USDT is seeded but unused.
      expect(repo.currencyInUse('USDT'), isFalse);
      expect(await repo.removeCurrency('USDT'), isTrue);
      expect(repo.settings.currencies.any((c) => c.code == 'USDT'), isFalse);

      // USD and EUR can arrive through bank SMS, so they stay defined:
      // an SMS approved after removal would be booked at a made-up rate.
      expect(repo.currencyInUse('USD'), isTrue);
      expect(await repo.removeCurrency('USD'), isFalse);
      expect(await repo.removeCurrency('EUR'), isFalse);
      await repo.updateSettings(
        repo.settings.copyWith(
          currencies: repo.settings.currencies
              .where((c) => c.code != 'USD')
              .toList(),
        ),
      );

      // Re-add and put it in use via a plan.
      await repo.upsertCurrency(
        const CurrencyDef(
          code: 'USD',
          name: 'US Dollar',
          symbol: r'$',
          rateToBase: 130000,
          decimals: 2,
        ),
      );
      await repo.addPlan(
        const Plan(
          id: 'usd-plan',
          name: 'Dollar plan',
          price: 5,
          currency: 'USD',
        ),
      );
      expect(repo.currencyInUse('USD'), isTrue);
      expect(await repo.removeCurrency('USD'), isFalse);
      expect(repo.settings.currencies.any((c) => c.code == 'USD'), isTrue);

      // Base currency is never removable, and its rate stays 1.
      expect(await repo.removeCurrency('IRT'), isFalse);
      await repo.upsertCurrency(
        const CurrencyDef(
          code: 'IRT',
          name: 'Toman',
          symbol: 'Toman',
          rateToBase: 999,
        ),
      );
      expect(repo.settings.base.rateToBase, 1);
      await expectLater(
        repo.upsertCurrency(
          const CurrencyDef(
            code: 'EUR',
            name: 'Euro',
            symbol: '€',
            rateToBase: 0,
          ),
        ),
        throwsArgumentError,
      );
    });

    test('PIN attempts lock out, persist, and refuse the right PIN', () async {
      await repo.setPin('2468');
      for (var i = 0; i < AppLock.maxFreeFailures - 1; i++) {
        expect(await repo.attemptPin('0000'), PinAttemptResult.wrong);
      }
      expect(
        await repo.attemptPin('0000'),
        PinAttemptResult.lockedOut,
        reason: 'the fifth wrong PIN trips the lockout',
      );
      expect(repo.pinLockedUntil, isNotNull);
      expect(
        await repo.attemptPin('2468'),
        PinAttemptResult.lockedOut,
        reason: 'even the correct PIN is refused during lockout',
      );

      // The throttle is on disk: a fresh repository over the same
      // store (app restart) and a backup restore both keep it.
      await repo.flushPinAttempts();
      final restarted = AppRepository(store: store);
      expect(restarted.pinLockedUntil, isNotNull);
      await repo.importData(freshBackup());
      expect(repo.pinLockedUntil, isNotNull);
      expect(repo.verifyPin('2468'), isTrue, reason: 'lock itself kept');

      // After the lockout expires the correct PIN works and resets.
      await store.savePinAttemptState(
        failures: AppLock.maxFreeFailures,
        lockedUntil: DateTime.now().subtract(const Duration(seconds: 1)),
      );
      await repo.reload();
      expect(await repo.attemptPin('2468'), PinAttemptResult.success);
      expect(store.pinAttemptState().failures, 0);
      expect(repo.pinLockedUntil, isNull);
    });
  });
}
