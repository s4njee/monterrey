import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/devices_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<_FakeSession> open(WidgetTester tester) async {
    final session = _FakeSession();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: DevicesPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    return session;
  }

  Future<void> choose(WidgetTester tester, String device, String action) async {
    await tester.tap(find.byTooltip('Options for $device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  testWidgets('lists what is signed in, and signs one out', (tester) async {
    final session = await open(tester);
    expect(find.text('App · This device'), findsOneWidget);
    expect(find.textContaining('Browser · Last used'), findsOneWidget);
    expect(find.text('Catalog token · Not used yet'), findsOneWidget);

    await choose(tester, 'Firefox on Linux', 'Sign out');
    expect(session.signedOut, isEmpty, reason: 'asks first');
    await tester.tap(find.widgetWithText(TextButton, 'Sign out'));
    await tester.pumpAndSettle();
    expect(session.signedOut, [2]);
    expect(find.text('Firefox on Linux'), findsNothing);
  });

  testWidgets('this device can be renamed but not signed out', (tester) async {
    final session = await open(tester);
    await tester.tap(find.byTooltip('Options for iPad mini'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out'), findsNothing);
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Bedside iPad');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(session.renamed, {1: 'Bedside iPad'});
    expect(find.text('Bedside iPad'), findsOneWidget);
  });

  testWidgets('a failure is shown and the list stays', (tester) async {
    final session = await open(tester);
    session.offline = true;
    await choose(tester, 'Library reader', 'Revoke');
    await tester.tap(find.widgetWithText(TextButton, 'Revoke'));
    await tester.pumpAndSettle();
    expect(find.text('Could not reach the server.'), findsOneWidget);
    expect(find.text('Library reader'), findsOneWidget);
  });
}

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));

  final list = <Json>[
    {'id': 1, 'kind': 'device', 'platform': 'ios', 'name': 'iPad mini'},
    {
      'id': 2,
      'kind': 'session',
      'name': 'Firefox on Linux',
      'lastUsedAt': 1766000000,
    },
    {'id': 3, 'kind': 'device', 'scope': 'opds', 'name': 'Library reader'},
  ];
  final signedOut = <int>[];
  final renamed = <int, String>{};
  bool offline = false;

  @override
  Future<List<Json>> devices() async => [
    for (final device in list) {...device, 'current': device['id'] == 1},
  ];

  @override
  Future<void> renameDevice(String input) => renameOtherDevice(1, input);

  @override
  Future<void> renameOtherDevice(int id, String input) async {
    renamed[id] = input;
    list.firstWhere((d) => d['id'] == id)['name'] = input;
  }

  @override
  Future<void> signOutDevice(int id) async {
    if (offline) throw const AppError('Could not reach the server.');
    signedOut.add(id);
    list.removeWhere((d) => d['id'] == id);
  }
}
