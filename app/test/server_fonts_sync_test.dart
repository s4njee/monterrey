import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/server_fonts.dart';

/// The app downloads each uploaded font once and keeps it (B3.9).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding blocks the network; this test talks to its own local server.
  setUp(() => HttpOverrides.global = null);

  test(
    'fonts are downloaded once, kept offline, dropped when removed',
    () async {
      const id = '0123456789abcdef';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.monterrey/fonts'),
            (call) async => true,
          );
      final root = await Directory.systemTemp.createTemp('monterrey-fonts');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/fonts/$id.woff2');

      var listed = [
        {'id': id, 'family': 'Brand Serif', 'format': 'woff2'},
      ];
      var downloads = 0;
      var failing = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final response = request.response;
        if (request.uri.path == '/api/fonts') {
          response.headers.contentType = ContentType.json;
          response.write(jsonEncode({'fonts': listed}));
        } else if (failing) {
          response.statusCode = 500;
        } else {
          downloads++;
          response.add([1, 2, 3]);
        }
        await response.close();
      });
      final api = MonterreyApi(
        Uri.parse('http://127.0.0.1:${server.port}'),
        token: 't',
      );
      addTearDown(api.close);
      final fonts = ServerFonts.instance;

      // A failed download isn't listed, and is tried again.
      await fonts.load(root);
      await fonts.sync(api);
      expect(fonts.fonts, isEmpty);
      failing = false;
      await Future.wait([fonts.sync(api), fonts.sync(api)]);
      expect(fonts.servable.single.family, 'Brand Serif');
      expect(await file.readAsBytes(), [1, 2, 3]);
      await fonts.sync(api);
      expect(downloads, 1);

      // The next launch, with the server gone.
      fonts.replaceForTest(root, const []);
      await fonts.load(root);
      final gone = MonterreyApi(Uri.parse('http://127.0.0.1:1'), token: 't');
      addTearDown(gone.close);
      await fonts.sync(gone);
      expect(fonts.servable.single.id, id);

      // The admin removes it.
      listed = [];
      await fonts.sync(api);
      expect(fonts.fonts, isEmpty);
      expect(await file.exists(), isFalse);
    },
  );
}
