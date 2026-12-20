import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/app_lock.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';
import 'package:poolland/data/models.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';

/// Repository-level regression tests for the SMS/PIN security review.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_sms_security');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
    await repo.reload();
  });

  tearDown(() async {
    await repo.flushPinAttempts();
    await repo.flushSmsDuplicates();
    await store.close();
    await tmp.delete(recursive: true);
  });

  final at = DateTime(2026, 12, 13, 12);

  SmsMessage msg(String id, String body, {int seconds = 0, String? address}) =>
      SmsMessage(
        id: id,
        address: address ?? 'BANKMELAT',
        body: body,
        date: at.add(Duration(seconds: seconds)),
      );

  group('Duplicate detection (finding 1)', () {
    test('two customers paying the same price seconds apart are both kept',
        () {
      final added = repo.importInboxSms([
        msg('a', 'واریز مبلغ 1,500,000 ریال\nمانده 10,000,000'),
        msg('b', 'واریز مبلغ 1,500,000 ریال\nمانده 11,500,000', seconds: 30),
      ]);
      expect(added, 2);
      expect(repo.smsSuggestions, hasLength(2));
      expect(store.loadSmsState(), isEmpty, reason: 'nothing auto-rejected');
      expect(repo.isPossibleDuplicateSms(repo.smsSuggestions.first), isFalse);
    });

    test('same amount with nothing to tell them apart: kept and flagged', () {
      final added = repo.importInboxSms([
        msg('a', 'واریز مبلغ 1,500,000 ریال'),
        msg('b', 'بانک ملت واریز مبلغ 1,500,000 ریال', seconds: 30),
      ]);
      expect(added, 2);
      for (final s in repo.smsSuggestions) {
        expect(repo.isPossibleDuplicateSms(s), isTrue);
      }
    });

    test('approving one of two unproven same-amount messages keeps the other',
        () async {
      repo.importInboxSms([
        msg('a', 'واریز مبلغ 1,500,000 ریال'),
        msg('b', 'بانک ملت واریز مبلغ 1,500,000 ریال', seconds: 30),
      ]);
      await repo.approveSms(
        repo.smsSuggestions.first,
        scope: TxnScope.business,
      );
      expect(repo.smsSuggestions, hasLength(1));
      expect(repo.isPossibleDuplicateSms(repo.smsSuggestions.single), isTrue);
    });

    test('a shared reference number collapses; the duplicate is recoverable',
        () async {
      repo.smsSuggestions = [
        SmsParser.parse(msg('a', 'واریز مبلغ 1,500,000 ریال پیگیری 9911')),
        SmsParser.parse(
          msg('b', 'بانک ملت واریز مبلغ 1,500,000 ریال پیگیری 9911',
              seconds: 20),
        ),
      ];
      final twinKey = repo.smsSuggestions.last.key;
      await repo.rejectSms(repo.smsSuggestions.first);
      expect(store.loadSmsState()[twinKey], SmsHistoryEntry.duplicateStatus);

      final dup = repo.smsHistory.firstWhere((e) => e.key == twinKey);
      expect(dup.wasDuplicate, isTrue);
      expect(dup.wasRejected, isTrue, reason: 'listed with the rejected');

      await repo.restoreRejectedSms(dup);
      expect(repo.smsSuggestions.single.key, twinKey);
      expect(repo.smsSuggestions.single.restored, isTrue);

      // A rule toggle re-parses the queue: the restored message stays.
      await repo.setSmsRuleEnabled('melli', false);
      expect(repo.smsSuggestions.single.key, twinKey);
      expect(repo.smsSuggestions.single.restored, isTrue);
    });
  });

  group('Receiver vs inbox key (finding 12)', () {
    test('the same SMS with a different timestamp is not queued twice',
        () async {
      const body = 'واریز مبلغ 1,500,000 ریال\nمانده 10,000,000';
      expect(repo.importInboxSms([msg('receiver', body)]), 1);
      // Inbox copy dated by the device, several minutes off the SMSC time.
      // It is not queued a second time, but it is not silently deleted
      // either: identical text is also what a second real deposit
      // looks like, so the copy is set aside as a duplicate the user
      // can find and restore.
      expect(repo.importInboxSms([msg('inbox-77', body, seconds: 300)]), 0);
      expect(repo.smsSuggestions, hasLength(1));
      final dup = repo.smsHistory.single;
      expect(dup.wasDuplicate, isTrue);
      expect(dup.message.body, body);
      await repo.flushSmsDuplicates();
      expect(store.loadSmsState()[dup.key], SmsHistoryEntry.duplicateStatus);

      await repo.restoreRejectedSms(dup);
      expect(repo.smsSuggestions, hasLength(2));
      expect(
        repo.smsSuggestions.where((s) => s.restored).single.key,
        dup.key,
      );
    });

    test(
        'a second identical deposit hours later is set aside, not deleted, '
        'and can be recorded', () async {
      // No balance or reference in the text: two customers paying the
      // same plan price produce word-for-word identical SMS.
      const body = 'واریز مبلغ 1,500,000 ریال';
      expect(repo.importInboxSms([msg('first', body)]), 1);
      await repo.approveSms(
        repo.smsSuggestions.single,
        scope: TxnScope.business,
      );
      expect(repo.transactions, hasLength(1));

      // Three hours later, the same text again: a plausible second
      // deposit. It must survive somewhere the user can act on it.
      expect(
        repo.importInboxSms([msg('second', body, seconds: 3 * 3600)]),
        0,
      );
      expect(repo.smsSuggestions, isEmpty);
      final dup = repo.smsHistory.firstWhere((e) => e.wasDuplicate);
      expect(dup.message.body, body);
      await repo.flushSmsDuplicates();
      expect(store.loadSmsState()[dup.key], SmsHistoryEntry.duplicateStatus);

      // A third identical deposit a day after the first is not
      // suppressed by the set-aside second one: duplicates the app
      // set aside must not chain and swallow every later deposit.
      expect(
        repo.importInboxSms([msg('third', body, seconds: 25 * 3600)]),
        1,
      );

      // The user confirms the second was real: restore and record it.
      await repo.restoreRejectedSms(dup);
      final restored = repo.smsSuggestions.firstWhere((s) => s.restored);
      await repo.approveSms(restored, scope: TxnScope.business);
      expect(repo.transactions, hasLength(2));
    });
  });

  group('Customer preselection (findings 2, 4)', () {
    test('two matching customers preselect nobody', () async {
      await repo.addCustomer(name: 'A', bankIdentifiers: ['1234']);
      await repo.addCustomer(name: 'B', bankIdentifiers: ['6104991234561234']);
      final sms = SmsParser.parse(
        msg('a', 'واریز مبلغ 1,500,000 ریال\nکارت 6104********1234'),
      );
      expect(repo.matchCustomerForSms(sms), isNull);
    });

    test('a single match is preselected; an untrusted sender is not',
        () async {
      final c = await repo.addCustomer(name: 'A', bankIdentifiers: ['1234']);
      const body = 'بانک ملت\nواریز مبلغ 1,500,000 ریال\nکارت 6104********1234';
      expect(repo.matchCustomerForSms(SmsParser.parse(msg('a', body)))?.id,
          c.id);
      final fake = SmsParser.parse(
        msg('b', body, address: '09121234567'),
      );
      expect(fake.senderTrusted, isFalse);
      expect(repo.matchCustomerForSms(fake), isNull);
    });
  });

  group('SMS text retention (finding 16)', () {
    test('old review records lose their text but stay deduplicated',
        () async {
      final m = msg('a', 'واریز مبلغ 1,500,000 ریال\nمانده 10,000,000');
      expect(repo.importInboxSms([m]), 1);
      await repo.rejectSms(repo.smsSuggestions.single);
      // Deletion is irreversible, so the default keeps text forever;
      // nothing is pruned until the user opts in to a period.
      expect(repo.smsBodyRetentionDays, 0, reason: 'default is keep forever');
      expect(
        await store.pruneSmsBodies(
          now: DateTime.now().add(const Duration(days: 3650)),
        ),
        0,
        reason: 'no pruning without an explicit retention choice',
      );
      expect(store.loadSmsHistory().single.message.body, isNotEmpty);

      await repo.setSmsBodyRetentionDays(90);
      final pruned = await store.pruneSmsBodies(
        now: DateTime.now().add(const Duration(days: 91)),
      );
      expect(pruned, 1);
      final history = store.loadSmsHistory().single;
      expect(history.message.body, isEmpty);
      expect(history.amount, 150000);
      expect(history.wasRejected, isTrue);

      await repo.reload();
      expect(repo.importInboxSms([m]), 0, reason: 'still known as reviewed');
      await repo.restoreRejectedSms(repo.smsHistory.single);
      expect(repo.smsSuggestions, isEmpty, reason: 'no text to review again');
    });

    test('retention can be changed and 0 keeps text forever', () async {
      await repo.setSmsBodyRetentionDays(0);
      expect(repo.smsBodyRetentionDays, 0);
      repo.importInboxSms([msg('a', 'واریز مبلغ 1,500,000 ریال')]);
      await repo.rejectSms(repo.smsSuggestions.single);
      expect(
        await store.pruneSmsBodies(
          now: DateTime.now().add(const Duration(days: 4000)),
        ),
        0,
      );
    });

    test('the retention choice survives backup and restore', () async {
      // "Keep forever" chosen explicitly, then a backup is taken.
      await repo.setSmsBodyRetentionDays(0);
      final backup = store.exportAll();
      expect(backup['smsBodyRetentionDays'], 0);

      // Restoring it must not reset the choice to a deleting period.
      await repo.setSmsBodyRetentionDays(90);
      await store.importAll(backup);
      expect(
        store.smsBodyRetentionDays(),
        0,
        reason: 'forever choice restored from the backup',
      );

      // A backup from before the choice was carried in the file
      // preserves the local choice instead of resetting it.
      final oldBackup = Map<String, dynamic>.from(backup)
        ..remove('smsBodyRetentionDays');
      await store.setSmsBodyRetentionDays(365);
      await store.importAll(oldBackup);
      expect(
        store.smsBodyRetentionDays(),
        365,
        reason: 'local choice preserved for an old backup',
      );

      // A corrupt retention value rejects the file before anything
      // is replaced.
      await expectLater(
        store.importAll({...backup, 'smsBodyRetentionDays': -1}),
        throwsFormatException,
      );
      expect(store.smsBodyRetentionDays(), 365);
    });
  });

  group('PIN (findings 14, 17)', () {
    test('trivial PINs are refused for a new PIN', () async {
      for (final pin in ['0000', '1234', '4321', '1212', '98765', '2580']) {
        expect(AppLock.isTrivialPin(pin), isTrue, reason: pin);
        await expectLater(repo.setPin(pin), throwsArgumentError);
      }
      for (final pin in ['2468', '1379', '58204', '903217']) {
        expect(AppLock.isTrivialPin(pin), isFalse, reason: pin);
      }
      expect(repo.hasAppLock, isFalse);
    });

    test('new hashes use PBKDF2; a legacy hash upgrades on unlock', () async {
      final fresh = AppLock.hash('2468');
      expect(fresh, startsWith('p2:'));
      expect(AppLock.verify('2468', fresh), isTrue);
      expect(AppLock.verify('2469', fresh), isFalse);
      expect(AppLock.needsRehash(fresh), isFalse);

      const salt = 'legacySalt';
      final digest = sha256
          .convert(utf8.encode('poolland:$salt:2468'))
          .toString();
      final legacy = '$salt:$digest';
      expect(AppLock.verify('2468', legacy), isTrue);
      expect(AppLock.needsRehash(legacy), isTrue);

      await repo.updateSettings(repo.settings.copyWith(pinHash: legacy));
      expect(await repo.attemptPin('2468'), PinAttemptResult.success);
      for (var i = 0; i < 50 && repo.settings.pinHash == legacy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(repo.settings.pinHash, startsWith('p2:'));
      expect(repo.verifyPin('2468'), isTrue);
    });

    test('a lockout survives the wall clock being moved back', () async {
      await repo.setPin('2468');
      final now = DateTime.now();
      // State as left by a lockout whose last failure is "in the future":
      // the clock was turned back after it.
      await store.savePinAttemptState(
        failures: 10,
        lockedUntil: now.subtract(const Duration(minutes: 1)),
        lockMs: const Duration(minutes: 15).inMilliseconds,
        lastFailureAt: now.add(const Duration(hours: 2)),
      );
      await repo.reload();
      expect(repo.pinLockedUntil, isNotNull);
      expect(await repo.attemptPin('2468'), PinAttemptResult.lockedOut);
      // Served once and re-anchored: the persisted wall-clock fields
      // no longer point into the future, so a restart cannot re-arm
      // the same lockout again.
      await repo.flushPinAttempts();
      final state = store.pinAttemptState();
      expect(state.lastFailureAt!.isAfter(now.add(const Duration(minutes: 1))),
          isFalse);
      expect(
        state.lockedUntil!.isAfter(now.add(const Duration(minutes: 16))),
        isFalse,
      );
      expect(repo.pinLockRemaining, lessThanOrEqualTo(AppLock.maxLockout));
    });

    test('a clock set far back cannot re-arm the lockout forever', () async {
      await repo.setPin('2468');
      final now = DateTime.now();
      // Lockout already tripped, then the clock was set a year back:
      // the last failure is far in the wall-clock future. The lockout
      // is served once (here, a short one), after which the correct
      // PIN must be checkable even though the wall clock is still
      // behind the last failure.
      await store.savePinAttemptState(
        failures: 10,
        lockedUntil: now.subtract(const Duration(minutes: 1)),
        lockMs: 30,
        lastFailureAt: now.add(const Duration(days: 365)),
      );
      await repo.reload();
      expect(repo.pinLockedUntil, isNotNull, reason: 'served once');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        await repo.attemptPin('2468'),
        PinAttemptResult.success,
        reason: 'correct PIN is checked, not refused until the '
            'wall clock catches up',
      );
      await repo.flushPinAttempts();
      expect(store.pinAttemptState().failures, 0);

      // Brute-force protection is unchanged: a wrong PIN after the
      // served lockout still counts and starts the next lockout.
      await store.savePinAttemptState(
        failures: 10,
        lockedUntil: now.subtract(const Duration(minutes: 1)),
        lockMs: 30,
        lastFailureAt: now.add(const Duration(days: 365)),
      );
      await repo.reload();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(await repo.attemptPin('0000'), PinAttemptResult.lockedOut);
      expect(repo.pinLockedUntil, isNotNull);
      expect(repo.pinLockRemaining, lessThanOrEqualTo(AppLock.maxLockout));
      await repo.flushPinAttempts();
      expect(store.pinAttemptState().failures, 11);
    });

    test('a legacy wall-clock-only lockout is bounded', () async {
      await repo.setPin('2468');
      // State as an older version stored it: only a deadline, here a
      // year out because the clock was moved back after it was set.
      await store.savePinAttemptState(
        failures: 10,
        lockedUntil: DateTime.now().add(const Duration(days: 365)),
      );
      await repo.reload();
      expect(repo.pinLockedUntil, isNotNull);
      expect(
        repo.pinLockRemaining,
        lessThanOrEqualTo(AppLock.maxLockout),
        reason: 'one maximum lockout, not a year',
      );
      expect(await repo.attemptPin('2468'), PinAttemptResult.lockedOut);
    });

    test('the lockout runs on a monotonic clock within the session',
        () async {
      await repo.setPin('2468');
      for (var i = 0; i < AppLock.maxFreeFailures; i++) {
        await repo.attemptPin('0000');
      }
      expect(repo.pinLockedUntil, isNotNull);
      final remaining = repo.pinLockRemaining;
      expect(remaining, greaterThan(Duration.zero));
      expect(remaining, lessThanOrEqualTo(AppLock.lockoutFor(5)));
      await repo.flushPinAttempts();
      final state = store.pinAttemptState();
      expect(state.lockMs, AppLock.lockoutFor(5).inMilliseconds);
      expect(state.lastFailureAt, isNotNull);
    });
  });
}
