import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';

/// What the app says when reaching a server goes wrong (backlog-v1.md L7.1).
void main() {
  Future<String> failure(Future<void> Function() call) async {
    try {
      await call();
    } on AppError catch (error) {
      return error.message;
    }
    fail('no error');
  }

  test(
    'a server with no accounts is told apart from a wrong password',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var needsSetup = true;
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response
          ..headers.contentType = ContentType.json;
        if (request.uri.path == '/api/setup') {
          response.write(jsonEncode({'needsSetup': needsSetup}));
        } else {
          response.statusCode = 401;
          response.write(jsonEncode({'error': 'wrong username or password'}));
        }
        await response.close();
      });
      final api = MonterreyApi(Uri.parse('http://127.0.0.1:${server.port}'));
      addTearDown(api.close);
      expect(await api.needsSetup(), isTrue);
      expect(
        await failure(() => api.login('reader', 'secret', deviceName: 'Test')),
        'Check your username and password.',
      );
      needsSetup = false;
      expect(await api.needsSetup(), isFalse);
    },
  );

  test('nothing listening says to check the port', () async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    final api = MonterreyApi(Uri.parse('http://127.0.0.1:$port'));
    addTearDown(api.close);
    expect(
      await failure(api.check),
      startsWith('Nothing answered at that address. Check the port number'),
    );
  });

  test('a name that does not resolve says to check the address', () async {
    final api = MonterreyApi(Uri.parse('https://no-such-host.invalid'));
    addTearDown(api.close);
    expect(
      await failure(api.check),
      startsWith('That server name wasn’t found.'),
    );
  });

  test('a self-signed certificate says what to use instead', () async {
    final dir = await Directory.systemTemp.createTemp('self-signed');
    addTearDown(() => dir.delete(recursive: true));
    final made = await Process.run('openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', //
      '-subj',
      '/CN=localhost',
      '-keyout',
      '${dir.path}/key.pem',
      '-out',
      '${dir.path}/cert.pem',
    ]);
    if (made.exitCode != 0) {
      return markTestSkipped('openssl is needed: ${made.stderr}');
    }
    final context = SecurityContext()
      ..useCertificateChain('${dir.path}/cert.pem')
      ..usePrivateKey('${dir.path}/key.pem');
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      context,
    );
    addTearDown(() => server.close(force: true));
    server.listen((request) => request.response.close());
    final api = MonterreyApi(Uri.parse('https://localhost:${server.port}'));
    addTearDown(api.close);
    expect(
      await failure(api.check),
      startsWith('The server’s HTTPS certificate isn’t trusted.'),
    );
  });

  test('https to a plain http server says to use http', () async {
    // Answers like any HTTP server that is sent a TLS greeting.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((socket) {
      socket.listen((_) async {
        socket.add(
          ascii.encode('HTTP/1.0 400 Bad Request\r\nContent-Length: 0\r\n\r\n'),
        );
        await socket.close();
      });
    });
    final api = MonterreyApi(Uri.parse('https://127.0.0.1:${server.port}'));
    addTearDown(api.close);
    expect(
      await failure(api.check),
      'That address doesn’t use HTTPS. Try it with http:// instead.',
    );
  });
}
