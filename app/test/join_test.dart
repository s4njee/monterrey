import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart' show Json;
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/join_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Invite links (backlog B14.2).
void main() {
  setUp(() => HttpOverrides.global = null);
  final secret = 'a' * 43;

  test('reads links as the desktop does', () {
    final shared = jsonDecode(
      File('../design/invite-links.json').readAsStringSync(),
    ) as Json;
    for (final item in (shared['cases'] as List).cast<Json>()) {
      final found = inviteLink(item['link'] as String);
      expect(found?.address, item['address'], reason: '$item');
      expect(found?.invite, item['invite'], reason: '$item');
    }
  });

  test('passes on what the server says about an invite', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    Json? asked;
    var status = 200;
    Json answer = {'username': '', 'new': true};
    server.listen((request) async {
      asked = jsonDecode(await utf8.decodeStream(request)) as Json;
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await request.response.close();
    });
    final api = MonterreyApi(Uri.parse('http://127.0.0.1:${server.port}'));
    addTearDown(api.close);
    expect((await api.join(secret))['new'], isTrue);
    expect(asked!.containsKey('password'), isFalse);

    Future<String> refused(int code, String said) async {
      status = code;
      answer = {'error': said};
      try {
        await api.join(secret, username: 'kit', password: 'a long password');
      } on AppError catch (error) {
        return error.message;
      }
      fail('no error');
    }

    const taken = 'That name is taken. Choose another.';
    const expired = 'This invite has expired or was used already.';
    expect(await refused(409, taken), taken);
    expect(await refused(404, expired), expired);
    expect(await refused(404, 'not found'), contains('too old for invites'));
    expect(asked!['username'], 'kit');
  });

  testWidgets('asks for a name only when the invite is for someone new', (
    tester,
  ) async {
    final session = _InvitedSession();
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPaperTheme(PaperTheme.day),
          home: JoinPage(session: session),
        ),
      );
      await tester.enterText(find.byType(TextField), 'the link');
      await tester.tap(find.text('Continue'));
      await tester.pump();
    }

    session.name = 'ben';
    await open();
    expect(find.textContaining('Welcome, ben'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Username'), findsNothing);

    session.name = null;
    await open();
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'kit');
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'a long password',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      'another password',
    );
    await tester.tap(find.text('Join'));
    await tester.pump();
    expect(find.text('The passwords don’t match.'), findsOneWidget);
    expect(session.joined, isNull);
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      'a long password',
    );
    await tester.tap(find.text('Join'));
    await tester.pump();
    expect(session.joined, ('the link', 'kit', 'a long password'));
  });
}

class _InvitedSession extends Session {
  _InvitedSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));
  String? name;
  (String, String, String)? joined;

  @override
  Future<String?> readInvite(String link) async => name;

  @override
  Future<void> join(String link, String name, String password) async =>
      joined = (link, name, password);
}
