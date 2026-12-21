import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/app_task_return.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/sms_page.dart';
import 'package:poolland/ui/theme.dart';

/// Returning to the previous app after a one-job visit: the
/// scheduler itself, and the bank-SMS notification recording flow
/// (in-app review must stay in the app).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReturnToPreviousAppScheduler', () {
    test('fires after the delay', () async {
      var moves = 0;
      final scheduler = ReturnToPreviousAppScheduler(
        mover: () async {
          moves++;
          return true;
        },
      );
      var fired = false;
      scheduler.schedule(
        const Duration(milliseconds: 30),
        onFired: () => fired = true,
      );
      expect(scheduler.isScheduled, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(moves, 1);
      expect(fired, isTrue);
      expect(scheduler.isScheduled, isFalse);
    });

    test('cancel prevents the return; rescheduling replaces', () async {
      var moves = 0;
      final scheduler = ReturnToPreviousAppScheduler(
        mover: () async {
          moves++;
          return true;
        },
      );
      scheduler.schedule(const Duration(milliseconds: 30));
      scheduler.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(moves, 0);

      scheduler.schedule(const Duration(milliseconds: 200));
      scheduler.schedule(const Duration(milliseconds: 30));
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(moves, 1, reason: 'only the replacement fires');
    });
  });

  group('bank-SMS notification recording', () {
    late Directory tmp;
    late LocalStore store;
    late AppRepository repo;

    const bankSms =
        'بانک ملت\n'
        'واریز مبلغ 1,500,000 ریال\n'
        'کارت 6104********1234';

    setUp(() async {
      AppLocalization.languageCode = 'en';
      tmp = await Directory.systemTemp.createTemp('poolland_sms_return');
      store = await LocalStore.openAt(tmp.path);
      repo = AppRepository(store: store);
      await repo.reload();
      await repo.updateSettings(
        repo.settings.copyWith(
          setupDone: true,
          permissionsIntroDone: true,
          persianDigits: false,
          languageCode: 'en',
        ),
      );
    });

    tearDown(() async {
      appTaskReturn.cancel();
      AppLocalization.languageCode = 'fa';
      await store.close();
      await tmp.delete(recursive: true);
    });

    Widget harness({required bool fromNotification}) {
      final key = repo.smsSuggestions.single.key;
      return ChangeNotifierProvider<AppRepository>.value(
        value: repo,
        child: MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => SmsPage(
                        openReviewKey: key,
                        fromNotification: fromNotification,
                      ),
                    ),
                  ),
                  child: const Text('open review'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> recordFromReview(WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.tap(find.text('open review'));
      // Bounded pumps: page, then the approval sheet opening.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Record transaction'), findsOneWidget);
      // The save writes to Hive: dispatch in the real zone, like
      // the record-sales widget tests, so no write strands in
      // FakeAsync.
      await tester.runAsync(() async {
        await tester.tap(find.text('Record transaction'));
        for (var i = 0; i < 100 && repo.transactions.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(repo.transactions, isNotEmpty);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('notification recording schedules the return',
        (tester) async {
      repo.importSmsText(bankSms);
      await tester.pumpWidget(harness(fromNotification: true));
      await recordFromReview(tester);
      expect(find.byType(SmsPage), findsNothing);
      expect(
        appTaskReturn.isScheduled,
        isTrue,
        reason: 'poolland hands the screen back after recording',
      );
      // The countdown elapses without touching anything. (On the
      // test host there is no Android task to move; the schedule
      // itself is the behaviour under test.)
      await tester.pump(const Duration(seconds: 2));
      expect(appTaskReturn.isScheduled, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('in-app recording stays in the app', (tester) async {
      repo.importSmsText(bankSms);
      await tester.pumpWidget(harness(fromNotification: false));
      await recordFromReview(tester);
      expect(find.byType(SmsPage), findsNothing);
      expect(
        appTaskReturn.isScheduled,
        isFalse,
        reason: 'dashboard/settings review never steps back',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
