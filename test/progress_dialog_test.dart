import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poolland/core/localization.dart';
import 'package:poolland/ui/widgets/progress_dialog.dart';

/// Regression tests for the PDF progress dialog dismissal: it must
/// close its own route only, never whatever happens to be on top
/// when the task ends.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppLocalization.languageCode = 'en';
  });

  final dialog = find.byKey(const ValueKey('progress_dialog'));

  Future<BuildContext> pumpHome(WidgetTester tester) async {
    late BuildContext homeContext;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            homeContext = context;
            return const Scaffold(body: Text('home'));
          },
        ),
      ),
    );
    await tester.pump();
    return homeContext;
  }

  testWidgets('closes itself when the task succeeds', (tester) async {
    final context = await pumpHome(tester);
    final task = Completer<int>();
    final result = runWithProgressDialog(
      context,
      'Creating PDF report…',
      () => task.future,
    );
    await tester.pump();
    expect(dialog, findsOneWidget);

    task.complete(42);
    await tester.pump(const Duration(milliseconds: 300));
    expect(await result, 42);
    expect(dialog, findsNothing);
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closes itself when the task throws', (tester) async {
    final context = await pumpHome(tester);
    final result = runWithProgressDialog<int>(
      context,
      'Creating PDF report…',
      () async => throw StateError('boom'),
    );
    // Attach before pumping so the task's error is never unhandled.
    final expectation = expectLater(result, throwsStateError);
    await tester.pump();
    await expectation;
    await tester.pump(const Duration(milliseconds: 300));
    expect(dialog, findsNothing);
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a route pushed over the dialog is not popped', (tester) async {
    final context = await pumpHome(tester);
    final task = Completer<void>();
    final result = runWithProgressDialog(
      context,
      'Creating PDF report…',
      () => task.future,
    );
    await tester.pump();
    expect(dialog, findsOneWidget);

    // Something else opens over the dialog while the task runs (the
    // quick-SMS sheet, the record-sales queue).
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('over')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('over'), findsOneWidget);

    task.complete();
    await tester.pump(const Duration(milliseconds: 300));
    await result;
    // The dialog removed itself from beneath; the covering route and
    // the page under it are untouched.
    expect(dialog, findsNothing);
    expect(find.text('over'), findsOneWidget);

    Navigator.of(context, rootNavigator: true).pop();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('home'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an already-closed dialog does not pop the page under it', (
    tester,
  ) async {
    final context = await pumpHome(tester);
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('page')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('page'), findsOneWidget);

    final task = Completer<void>();
    final result = runWithProgressDialog(
      context,
      'Creating PDF report…',
      () => task.future,
    );
    await tester.pump();
    expect(dialog, findsOneWidget);

    // Something else closes the dialog before the task ends.
    Navigator.of(context, rootNavigator: true).pop();
    await tester.pump(const Duration(milliseconds: 300));
    expect(dialog, findsNothing);
    expect(find.text('page'), findsOneWidget);

    task.complete();
    await tester.pump(const Duration(milliseconds: 300));
    await result;
    // The blind pop used to take 'page' with it here.
    expect(find.text('page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
