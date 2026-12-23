import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/slow_work.dart';

/// Changing a setting says it's on its way only when it takes a while (B16.8).
void main() {
  testWidgets('a line shows for slow work alone, until all of it is done', (
    tester,
  ) async {
    final work = SlowWork();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: SlowWorkLine(work: work),
      ),
    );
    final line = find.byType(LinearProgressIndicator);

    unawaited(work.watch(Future.delayed(const Duration(milliseconds: 200))));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
    expect(line, findsNothing);

    final first = Completer<void>();
    final second = Completer<void>();
    unawaited(work.watch(first.future));
    await tester.pump(const Duration(milliseconds: 200));
    unawaited(work.watch(second.future).catchError((Object _) {}));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(line, findsOneWidget);
    first.complete();
    await tester.pump();
    expect(line, findsOneWidget);
    second.completeError('no');
    await tester.pump();
    await tester.pump();
    expect(line, findsNothing);

    // Leaving the book while a change is made.
    final last = Completer<void>();
    unawaited(work.watch(last.future));
    await tester.pumpWidget(const SizedBox());
    work.dispose();
    last.complete();
    await tester.pump(const Duration(seconds: 1));
  });
}
