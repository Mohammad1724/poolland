import 'dart:async';

import 'package:material_ui/material_ui.dart';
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

  // Bounded pumping only: the dialog's spinner animates forever, so
  // pumpAndSettle would hang, and awaiting a fake-zone future directly
  // can stall once its completion microtask has already been flushed
  // by a pump. Poll a completion flag with fixed pumps instead.
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() done, {
    int maxPumps = 20,
  }) async {
    for (var i = 0; i < maxPumps && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue, reason: 'condition not met after bounded pumps');
  }

  // A popped/removed dialog route stays in the overlay until its exit
  // animation finalizes on a later frame, so a single fixed-duration
  // pump can still see it. Wait (bounded) for it to actually leave.
  Future<void> pumpUntilGone(WidgetTester tester) =>
      pumpUntil(tester, () => dialog.evaluate().isEmpty);

  // A pushed page route is offstage until its entrance transition
  // finishes, and a fixed pump of exactly the transition duration
  // lands on the boundary frame where it is still offstage (the
  // 'page' route was built but find.text saw nothing). Wait
  // (bounded) for the finder to actually match instead of guessing
  // a duration.
  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) =>
      pumpUntil(tester, () => finder.evaluate().isNotEmpty);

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

    int? value;
    unawaited(result.then((v) => value = v));
    task.complete(42);
    await pumpUntil(tester, () => value != null);
    await pumpUntilGone(tester);
    expect(value, 42);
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
    Object? error;
    unawaited(
      result.then<void>((_) {}, onError: (Object e) => error = e),
    );
    await pumpUntil(tester, () => error != null);
    expect(error, isStateError);
    await pumpUntilGone(tester);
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
    await pumpUntilFound(tester, find.text('over'));
    expect(find.text('over'), findsOneWidget);

    var finished = false;
    unawaited(result.then((_) => finished = true));
    task.complete();
    await pumpUntil(tester, () => finished);
    await pumpUntilGone(tester);
    // The dialog removed itself from beneath; the covering route and
    // the page under it are untouched.
    expect(dialog, findsNothing);
    expect(find.text('over'), findsOneWidget);

    Navigator.of(context, rootNavigator: true).pop();
    await pumpUntil(
      tester,
      () => find.text('home').evaluate().isNotEmpty,
    );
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
    await pumpUntilFound(tester, find.text('page'));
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
    await pumpUntilGone(tester);
    expect(dialog, findsNothing);
    expect(find.text('page'), findsOneWidget);

    var finished = false;
    unawaited(result.then((_) => finished = true));
    task.complete();
    await pumpUntil(tester, () => finished);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    // The blind pop used to take 'page' with it here.
    expect(find.text('page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
