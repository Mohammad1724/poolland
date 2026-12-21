import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalCupertinoLocalizations, GlobalMaterialLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:poolland/core/format_utils.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/core/sms/sms_models.dart';
import 'package:poolland/core/sms/sms_parser.dart';
import 'package:poolland/data/repository.dart';
import 'package:poolland/data/store.dart';
import 'package:poolland/ui/forms/sms_review_sheet.dart';
import 'package:poolland/ui/theme.dart';
import 'package:poolland/ui/widgets/widgets.dart';

/// The review sheet surfaces the SMS safety findings to the user: a bank
/// text from a personal number, and a unit the SMS never stated.
void main() {
  late Directory tmp;
  late LocalStore store;
  late AppRepository repo;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('poolland_sms_review_safety');
    store = await LocalStore.openAt(tmp.path);
    repo = AppRepository(store: store);
  });

  tearDown(() async {
    await store.close();
    await tmp.delete(recursive: true);
  });

  Widget wrap(Widget child) {
    AppLocalization.languageCode = 'en';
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
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );
  }

  testWidgets('a bank SMS from a personal number shows a warning', (
    tester,
  ) async {
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'fake',
        address: '09121234567',
        body: 'بانک ملت\nواریز 50,000,000 ریال',
        date: DateTime.now(),
      ),
    );
    expect(sms.senderTrusted, isFalse);
    await tester.pumpWidget(wrap(SmsReviewSheet(sms: sms)));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('sms_review_untrusted_sender')),
      findsOneWidget,
    );
    expect(find.textContaining('09121234567'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a unitless amount asks Rials or Tomans and converts', (
    tester,
  ) async {
    final sms = SmsParser.parse(
      SmsMessage(
        id: 'unitless',
        address: '',
        body: 'واریز 250,000',
        date: DateTime.now(),
      ),
    ).asManual();
    expect(sms.amount, 25000);
    await tester.pumpWidget(wrap(SmsReviewSheet(sms: sms)));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('sms_review_unit_toggle')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('sms_review_untrusted_sender')),
        findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Tomans'));
    await tester.pump();
    final amountField = tester.widget<TextField>(
      find.descendant(
        of: find.byType(AmountField),
        matching: find.byType(TextField),
      ),
    );
    expect(parseAmount(amountField.controller!.text), 250000);
    expect(tester.takeException(), isNull);
  });
}
