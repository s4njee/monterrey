import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/pdf_flow.dart';

void main() {
  final shared =
      jsonDecode(File('../design/pdf-text.json').readAsStringSync()) as Map;
  for (final c in (shared['cases'] as List).cast<Map<String, dynamic>>()) {
    test(c['name'], () {
      expect(flowText((c['lines'] as List).join('\n')), c['paragraphs']);
    });
  }
}
