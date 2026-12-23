import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart' show Json;
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/connect_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Codes from an authenticator app and single sign-on (backlog B14.3).
void main() {
  setUp(() => HttpOverrides.global = null);

  Future<Uri> serve(
    ({int status, Json data}) Function(String path, Json asked) answer,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = await utf8.decodeStream(request);
      final reply = answer(
        '${request.uri}',
        body.isEmpty ? {} : jsonDecode(body) as Json,
      );
      request.response
        ..statusCode = reply.status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply.data));
      await request.response.close();
    });
    return Uri.parse('http://127.0.0.1:${server.port}');
  }

  test('sends a code only when there is one', () async {
    final asked = <Json>[];
    final api = MonterreyApi(
      await serve((path, data) {
        asked.add(data);
        return switch (data['code']) {
          null => (status: 428, data: {'error': 'Enter the code.'}),
          '123456' => (status: 200, data: {'token': 't'}),
          _ => (status: 403, data: {'error': 'no'}),
        };
      }),
    );
    addTearDown(api.close);
    Future<Json> login([String? code]) =>
        api.login('kit', 'a long password', deviceName: 'Pixel', code: code);
    Matcher refused(int status, String words) => throwsA(
      isA<AppError>()
          .having((e) => e.status, 'status', status)
          .having((e) => e.message, 'message', contains(words)),
    );
    await expectLater(login(), refused(MonterreyApi.codeNeeded, ''));
    expect(asked.single.containsKey('code'), isFalse);
    await expectLater(login('1'), refused(403, 'That code isn’t right'));
    expect((await login('123456'))['token'], 't');
  });

  test('signs in with the provider in the browser', () async {
    Json? finished;
    final session = Session(
      LocalLibrary(Directory.systemTemp, NativeDatabase.memory()),
    );
    session.server = await serve((path, data) {
      if (path == '/api/info') {
        return (status: 200, data: {'singleSignOn': 'Authentik'});
      }
      finished = data;
      return (status: 403, data: {'error': 'The sign-in was cancelled.'});
    });
    expect(await session.provider(), 'Authentik');

    Uri? opened;
    session.browse = (page) async {
      opened = page;
      return '${page.queryParameters['redirect']}?code=abc';
    };
    await expectLater(
      session.signInWithProvider(),
      throwsA(
        isA<AppError>().having(
          (e) => e.message,
          'message',
          'The sign-in was cancelled.',
        ),
      ),
    );
    expect(opened!.path, '/api/auth/oidc');
    expect(
      opened!.queryParameters['redirect'],
      'dev.monterrey.monterrey://signed-in',
    );
    expect(finished!['code'], 'abc');
    expect(
      opened!.queryParameters['challenge'],
      base64Url
          .encode(
            sha256.convert(ascii.encode(finished!['verifier'] as String)).bytes,
          )
          .replaceAll('=', ''),
    );

    finished = null;
    session.browse = (_) => throw PlatformException(code: 'CANCELED');
    expect(await session.signInWithProvider(), isFalse);
    expect(finished, isNull);
  });

  testWidgets('asks for the code after the password', (tester) async {
    final session = _CodeSession();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ConnectPage(session: session, signIn: true),
      ),
    );
    await tester.pump();
    expect(find.text('Sign in with Authentik'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'kit');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await tester.tap(find.text('Sign in').last);
    await tester.pump();
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('code')), '123 456');
    await tester.tap(find.text('Sign in').last);
    await tester.pump();
    expect(session.asked, [('kit', 'pw', null), ('kit', 'pw', '123 456')]);

    await tester.tap(find.text('Start again'));
    await tester.pump();
    expect(find.widgetWithText(TextField, 'Username'), findsOneWidget);
  });
}

class _CodeSession extends Session {
  _CodeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory())) {
    server = Uri.parse('http://books.test');
  }
  final asked = <(String, String, String?)>[];

  @override
  Future<String> provider() async => 'Authentik';

  @override
  Future<void> signIn(
    String name,
    String password, {
    String? code,
    String? deviceName,
  }) async {
    asked.add((name, password, code));
    throw const AppError('A code.', status: MonterreyApi.codeNeeded);
  }
}
