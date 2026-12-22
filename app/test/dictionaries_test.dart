import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/dictionaries.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/word_panel.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

const _id = '0123456789abcdef';

/// A dictionary as the server makes it.
void _write(String path) {
  final db = sqlite3.open(path);
  db.execute('''
    CREATE TABLE entries (id INTEGER PRIMARY KEY, word TEXT, body TEXT);
    CREATE TABLE keys (key TEXT, entry INTEGER);
    INSERT INTO entries VALUES (1, 'lamp', 'A light.'), (2, 'write', 'To put down words.');
    INSERT INTO keys VALUES ('lamp', 1), ('write', 2), ('wrote', 2);
    PRAGMA user_version = 1;
  ''');
  db.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);
  tearDown(Dictionaries.instance.clearForTest);

  test('dictionaries are downloaded once and answer offline', () async {
    final root = await Directory.systemTemp.createTemp('monterrey-dict');
    addTearDown(() => root.delete(recursive: true));
    final made = '${root.path}/made.sqlite';
    _write(made);

    var listed = [
      {'id': _id, 'name': 'Plain Words'},
    ];
    var downloads = 0;
    var cut = true;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      if (request.uri.path == '/api/dictionaries') {
        response.headers.contentType = ContentType.json;
        response.write(jsonEncode({'dictionaries': listed}));
        await response.close();
        return;
      }
      final bytes = await File(made).readAsBytes();
      if (cut) {
        // The connection drops part of the way through.
        final socket = await response.detachSocket(writeHeaders: false);
        socket.write(
          'HTTP/1.1 200 OK\r\nContent-Length: ${bytes.length}\r\n\r\n',
        );
        socket.add(bytes.sublist(0, 100));
        await socket.flush();
        socket.destroy();
        return;
      }
      downloads++;
      response.add(bytes);
      await response.close();
    });
    final api = MonterreyApi(
      Uri.parse('http://127.0.0.1:${server.port}'),
      token: 't',
    );
    addTearDown(api.close);
    final all = Dictionaries.instance;

    await all.load(root);
    await all.sync(api);
    expect(all.kept, isEmpty);
    cut = false;
    await all.sync(api);
    await all.sync(api);
    expect(downloads, 1);

    // The next launch, with the server gone.
    all.clearForTest();
    await all.load(root);
    expect(all.kept.single.name, 'Plain Words');
    expect(all.lookUp('Lamps').single.entries.single.text, 'A light.');
    expect(all.lookUp('wrote').single.entries.single.word, 'write');
    expect(all.lookUp('zebra'), isEmpty);

    // The admin removes it.
    listed = [];
    await all.sync(api);
    expect(all.kept, isEmpty);
    expect(File('${root.path}/dictionaries/$_id.sqlite').existsSync(), isFalse);
  });

  testWidgets('the panel shows a word and keeps it when asked to', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('monterrey-dict');
    addTearDown(() => root.deleteSync(recursive: true));
    final dir = Directory('${root.path}/dictionaries')..createSync();
    _write('${dir.path}/$_id.sqlite');
    File('${dir.path}/index.json').writeAsStringSync(
      jsonEncode([
        {'id': _id, 'name': 'Plain Words'},
      ]),
    );
    final local = LocalLibrary(root, NativeDatabase.memory());
    final session = Session(local);
    addTearDown(session.dispose);
    await tester.runAsync(() => Dictionaries.instance.load(root));

    WordPanelAction? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => chosen = await showWordPanel(
                context,
                session: session,
                bookId: 'b1',
                term: 'lamps',
                elsewhere: 'Other apps and web',
                translate: true,
                sentence: 'The lamps burned.',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Plain Words'), findsOneWidget);
    expect(find.text('A light.'), findsOneWidget);
    expect(session.words(), isEmpty);

    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    final word = session.words().single;
    expect((word.word, word.meaning), ('lamps', 'A light.'));
    expect(word.sentence, 'The lamps burned.');

    await tester.tap(find.text('Translate'));
    await tester.pumpAndSettle();
    expect(chosen, WordPanelAction.translate);
  });
}
