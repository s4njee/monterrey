import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';

import 'downloads_test.dart' show FakeTransport;

/// An update keeps what is on the device (backlog-v1.md L7.7): the database and
/// sign-in as v1.0.0-rc.1 left them open with today's code, still signed in,
/// with the book still downloaded and nothing unsent lost. A schema change must
/// migrate test/fixtures/rc1-library.sql and keep this test passing.
void main() {
  // sha256('http://192.168.1.10:8080|1'): names the account's rows and folders.
  const account =
      'e9a3f1ead49779cbafebe9c6c5b6572c4536f0928ae56302497ace9b05afd61b';
  // sha256('b1'): the downloaded book's file name.
  const bookFile =
      'books/$account/7dc96f776c8423e57a2785489a3f9c43fb6e756876d6ad9a9cac4aa4e72ec193.epub';

  test(
    'the first release candidate\'s data opens signed in and downloaded',
    () async {
      final root = await Directory.systemTemp.createTemp('monterrey-upgrade');
      addTearDown(() => root.delete(recursive: true));
      final sql = await File('test/fixtures/rc1-library.sql').readAsString();
      final file = File('${root.path}/library.sqlite');
      final local = LocalLibrary(
        root,
        NativeDatabase(file, setup: (db) => db.execute(sql)),
      );
      addTearDown(local.close);
      File('${root.path}/$bookFile')
        ..createSync(recursive: true)
        ..writeAsStringSync('eleven byte');
      FlutterSecureStorage.setMockInitialValues({
        'monterrey.session': jsonEncode({
          'server': 'http://192.168.1.10:8080',
          'away': 'http://100.100.1.2:8080',
          'id': 1,
          'username': 'reader',
          'token': 'device-token',
          'deviceId': 7,
          'deviceName': 'Pixel 9',
        }),
      });

      final session = Session(local, downloadTransport: FakeTransport())
        ..healthy = (_) async => false; // offline: nothing may need the server
      addTearDown(session.dispose);
      await session.initialize();

      expect(session.startupError, isNull);
      expect(session.authenticated, isTrue, reason: 'no sign-in again');
      expect(
        session.account,
        account,
        reason: 'the account key names the data',
      );
      expect((session.username, session.deviceName), ('reader', 'Pixel 9'));
      expect(session.away, Uri.parse('http://100.100.1.2:8080'));
      final book = Book({
        'id': 'b1',
        'format': 'epub',
        'file': {'size': 11},
      });
      expect(session.downloaded(book), isTrue, reason: 'no download again');
      expect((await session.offlineBooks()).map((b) => b.title), [
        'A Downloaded Book',
      ]);
      expect(local.download(account, book).path, '${root.path}/$bookFile');

      final state = (await local.states(account))['b1']!;
      expect(state['totalProgression'], 0.42);
      expect(state['progressUpdatedAt'], 1765000001000);
      expect(await local.setting(account, 'theme'), 'dark');
      expect(await local.setting(account, 'epub.pages'), 'two');
      final pending = await SyncJournal(local).pending(account);
      expect(pending.map((r) => (r.kind, r.id)), [(SyncKind.highlight, 'h1')]);
      final marks = await session.readingMarks(account, 'b1');
      expect(marks.map((m) => m.id), ['m1']);
      final cached = await local
          .customSelect('SELECT seq FROM sync_cache')
          .get();
      expect(cached.single.read<int>('seq'), 12);
    },
  );
}
