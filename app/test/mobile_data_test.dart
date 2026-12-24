import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/build_info.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_source.dart';

void main() {
  test(
    'LAN addresses default to HTTP and other addresses default to HTTPS',
    () {
      expect(
        serverAddress(' 192.168.1.17:8080/ ').toString(),
        'http://192.168.1.17:8080',
      );
      expect(serverAddress('reader.local').scheme, 'http');
      expect(serverAddress('100.64.0.5').scheme, 'http');
      expect(serverAddress('[fd00::1]:8080').scheme, 'http');
      expect(serverAddress('http://127.0.0.1:8080').scheme, 'http');
      expect(serverAddress('reading.example').scheme, 'https');
      for (final address in [
        'http://100.128.0.5',
        'http://172.32.0.1',
        'http://192.0.2.1',
        'http://reading.example',
        'https://u:p@reading.example',
        'https://reading.example:99999',
        'https://reading.example/path',
      ]) {
        expect(
          () => serverAddress(address),
          throwsA(isA<AppError>()),
          reason: address,
        );
      }
    },
  );

  test(
    'device login, bearer request and expired token follow the server contract',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final methods = <String>[];
      final requests = <String, Json>{};
      String? bearer;
      var apiVersion = 1;
      server.listen((request) async {
        methods.add('${request.method} ${request.uri.path}');
        final response = request.response;
        if (request.uri.path == '/healthz') {
          response.write('ok\n');
        } else {
          response.headers.contentType = ContentType.json;
          final data = switch (request.uri.path) {
            '/api/info' => {
              'service': 'monterrey',
              'version': 'dev',
              'apiVersion': apiVersion,
            },
            '/api/auth/login' => {
              'user': {'id': 1, 'username': 'reader'},
              'token': 'device-fixture',
            },
            _ => {'error': 'unauthorized'},
          };
          if (request.method == 'POST') {
            requests[request.uri.path] =
                jsonDecode(await utf8.decoder.bind(request).join()) as Json;
          }
          if (request.uri.path == '/api/home') {
            bearer = request.headers.value(HttpHeaders.authorizationHeader);
            response.statusCode = 401;
          }
          response.write(jsonEncode(data));
        }
        await response.close();
      });

      final origin = Uri.parse('http://127.0.0.1:${server.port}');
      final probe = MonterreyApi(origin);
      addTearDown(probe.close);
      await probe.check();
      apiVersion = 2;
      await expectLater(
        probe.check(),
        throwsA(
          isA<AppError>().having(
            (error) => error.message,
            'version error',
            contains('update the app'),
          ),
        ),
      );
      final login = await probe.login(
        'reader',
        'a test password',
        deviceName: 'Galaxy Tab S9',
      );
      expect(requests['/api/auth/login']?['client'], 'device');
      expect(requests['/api/auth/login']?['deviceName'], 'Galaxy Tab S9');

      var expired = false;
      final api = MonterreyApi(
        origin,
        token: login['token'] as String,
        onUnauthorized: () => expired = true,
      );
      addTearDown(api.close);
      await expectLater(
        api.home(),
        throwsA(isA<AppError>().having((error) => error.status, 'status', 401)),
      );
      expect(bearer, 'Bearer device-fixture');
      expect(expired, isTrue);
      expect(
        methods,
        containsAllInOrder([
          'GET /healthz',
          'GET /api/info',
          'POST /api/auth/login',
          'GET /api/home',
        ]),
      );
      expect(
        () => api.endpoint('//outside.example/book.epub'),
        throwsA(isA<AppError>()),
      );
    },
  );

  test('a server this app is too old for says so', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const update = 'This server needs version 9.0.0 of the app or later.';
    final clients = <String?>{};
    server.listen((request) async {
      clients.add(request.headers.value('X-Monterrey-Client'));
      request.response
        ..statusCode = 426
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': update, 'oldest': '9.0.0'}));
      await request.response.close();
    });
    var expired = false;
    final api = MonterreyApi(
      Uri.parse('http://127.0.0.1:${server.port}'),
      token: 'fixture',
      onUnauthorized: () => expired = true,
    );
    addTearDown(api.close);
    await expectLater(
      api.home(),
      throwsA(
        isA<AppError>()
            .having((error) => error.message, 'message', update)
            .having((error) => error.status, 'status', updateNeeded)
            .having((error) => error.unreachable, 'unreachable', isFalse),
      ),
    );
    expect(clients, {'app/$appVersion'});
    expect(expired, isFalse);
  });

  test('download records and durable reading state are separate and account scoped', () async {
    final dir = await Directory.systemTemp.createTemp('monterrey-local-test');
    addTearDown(() => dir.delete(recursive: true));
    final databaseFile = File('${dir.path}/library.sqlite');
    final book = Book({'id': 'one', 'title': 'Example', 'format': 'epub'});
    final local = LocalLibrary(dir, NativeDatabase(databaseFile));
    await local.cacheBook('account-a', book);
    await local.markOpened('account-a', book.id, 111);
    final locator = {
      'href': 'chapter.xhtml',
      'locations': {'position': 12, 'totalProgression': 0.3},
    };
    await local.savePosition('account-a', book.id, locator, 0.3);
    await local.setStatus('account-a', book.id, 'finished');
    await local.forgetDownload('account-a', book);
    await local.close();

    final reopened = LocalLibrary(dir, NativeDatabase(databaseFile));
    addTearDown(reopened.close);
    expect(await reopened.downloadRecords('account-a'), isEmpty);
    expect(await reopened.states('account-b'), isEmpty);
    expect((await reopened.states('account-a'))[book.id], {
      'lastOpenedAt': 111,
      'locator': locator,
      'totalProgression': 0.3,
      'status': 'finished',
    });
  });

  test(
    'comic archive reads the same page twice and keeps natural page order',
    () async {
      final dir = await Directory.systemTemp.createTemp('monterrey-comic-test');
      addTearDown(() => dir.delete(recursive: true));
      final bytes = List<int>.filled(1024, 42);
      final archive = Archive();
      for (final entry in [
        'pages/10.png',
        'pages/2.png',
        '__MACOSX/2.png',
        'pages/.hidden.png',
        'ComicInfo.xml',
      ]) {
        archive.addFile(ArchiveFile(entry, bytes.length, bytes));
      }
      final file = await File('${dir.path}/comic.cbz')
          .writeAsBytes(ZipEncoder().encode(archive)!);
      final comic = await ComicArchive.open(file);
      addTearDown(comic.close);
      expect(comic.entries, ['pages/2.png', 'pages/10.png']);
      expect(await comic.read(comic.entries.first), bytes);
      expect(await comic.read(comic.entries.first), bytes);
      expect(await comic.read(comic.entries.last), bytes);
    },
  );
}
