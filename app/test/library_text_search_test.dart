import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';

void main() {
  test(
    'Library requests text matches and keeps their exact reader locators',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Uri>[];
      final anchor = {
        'href': 'OEBPS/ch2.xhtml',
        'type': 'application/xhtml+xml',
        'locations': {'position': 2, 'progression': 0.4},
        'text': {'before': 'A bronze ', 'highlight': 'telescope'},
      };
      server.listen((request) async {
        requests.add(request.uri);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'items': [
              {
                'id': 'book',
                'title': 'Fixture',
                'format': 'epub',
                'textMatches': [
                  {
                    'snippet': {
                      'before': '… a bronze ',
                      'highlight': 'telescope',
                    },
                    'locator': anchor,
                  },
                ],
              },
            ],
          }),
        );
        await request.response.close();
      });
      final api = MonterreyApi(
        Uri(scheme: 'http', host: server.address.address, port: server.port),
      );
      final shelf = await api.books();
      final response = await api.books(
        query: 'bronze telescope',
        cursor: 'NEXT',
      );
      expect(requests.first.queryParameters.containsKey('text'), isFalse);
      expect(requests.last.path, '/api/books');
      expect(requests.last.queryParameters, containsPair('text', '1'));
      expect(
        requests.last.queryParameters,
        containsPair('q', 'bronze telescope'),
      );
      expect(requests.last.queryParameters, containsPair('cursor', 'NEXT'));

      final book = Book((response['items'] as List).single as Json);
      final hit = book.withState({'status': 'reading'}).textMatches.single;
      expect(hit.highlight, 'telescope');
      expect(hit.before, '… a bronze ');
      expect(hit.locator, anchor);
      expect(locatorPosition(hit.locator), 2);
      expect(Book({'id': 'older-server'}).textMatches, isEmpty);
      expect(shelf['items'], isNotEmpty);
    },
  );
}
