// KOReader's place on a book's page (backlog B12.2).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/pages/koreader_place.dart';
import 'package:monterrey/theme/paper_theme.dart';

class _Api extends MonterreyApi {
  _Api(this.place) : super(Uri.parse('http://127.0.0.1:9'));
  final Json? place;
  bool offline = false;

  @override
  Future<Json?> koreaderPlace(String id) async =>
      offline ? throw const AppError('Offline', unreachable: true) : place;
}

void main() {
  final book = Book({'id': 'b', 'title': 'Emma', 'format': 'epub'});
  final place = <String, dynamic>{
    'device': 'Kobo',
    'updatedAt': DateTime(2026, 12, 23, 18, 4).millisecondsSinceEpoch,
    'percentage': 0.426,
    'locator': <String, dynamic>{'href': 'c.xhtml', 'type': 'text/html'},
  };

  Future<List<Json>> show(WidgetTester tester, _Api api) async {
    final opened = <Json>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: KoreaderPlace(api: api, book: book, onOpen: opened.add),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return opened;
  }

  testWidgets('is offered, and opens only when chosen', (tester) async {
    final opened = await show(tester, _Api(place));
    expect(find.textContaining('KOReader: 43% on Kobo, '), findsOneWidget);
    expect(opened, isEmpty);
    await tester.tap(find.text('Use this place'));
    expect(opened.single['href'], 'c.xhtml');
  });

  testWidgets('says nothing without one, or offline', (tester) async {
    await show(tester, _Api(null));
    expect(find.byType(TextButton), findsNothing);
    await show(tester, _Api(place)..offline = true);
    expect(find.byType(TextButton), findsNothing);
  });
}
