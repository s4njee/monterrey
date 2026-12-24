import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/change_password_page.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/paper_widgets.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<_FakeSession> open(WidgetTester tester, {List<bool?>? results}) async {
    final session = _FakeSession();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              final changed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => ChangePasswordPage(session: session),
                ),
              );
              results?.add(changed);
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> fill(
    WidgetTester tester,
    String current,
    String next,
    String confirm,
  ) async {
    await tester.enterText(
      find.widgetWithText(TextField, 'Current password'),
      current,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'New password'),
      next,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Repeat password'),
      confirm,
    );
    await tester.tap(find.byType(PillButton));
    await tester.pump();
  }

  testWidgets('checks the new password before asking the server', (
    tester,
  ) async {
    final session = await open(tester);
    await fill(tester, 'root', 'short', 'short');
    expect(
      find.text('The new password must be at least 10 characters.'),
      findsOneWidget,
    );
    await fill(tester, 'root', 'a long new password', 'a different one!');
    expect(find.text('The new passwords don’t match.'), findsOneWidget);
    expect(session.calls, isEmpty);
  });

  testWidgets('shows the server’s answer for a wrong current password', (
    tester,
  ) async {
    final session = await open(tester);
    await fill(tester, 'not it', 'a long new password', 'a long new password');
    await tester.pumpAndSettle();
    expect(session.calls, [('not it', 'a long new password')]);
    expect(find.text('Your current password is wrong.'), findsOneWidget);
    expect(
      find.byType(ChangePasswordPage),
      findsOneWidget,
      reason: 'stays on the screen',
    );
  });

  testWidgets('closes with true once changed', (tester) async {
    final results = <bool?>[];
    final session = await open(tester, results: results);
    await fill(tester, 'root', 'a long new password', 'a long new password');
    await tester.pumpAndSettle();
    expect(session.calls, [('root', 'a long new password')]);
    expect(results, [true]);
    expect(find.byType(ChangePasswordPage), findsNothing);
  });
}

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));
  final calls = <(String, String)>[];

  @override
  Future<void> changePassword(String current, String next) async {
    calls.add((current, next));
    if (current != 'root') {
      throw const AppError('Your current password is wrong.', status: 403);
    }
  }
}
