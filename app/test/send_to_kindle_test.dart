// Emailing a book to a Kindle from the app (backlog B12.3).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/pages/send_to_kindle.dart';
import 'package:monterrey/theme/paper_theme.dart';

class _Api extends MonterreyApi {
  _Api({this.address = ''}) : super(Uri.parse('http://127.0.0.1:9'));
  String address;
  String? refusal;
  final sent = <String>[];

  @override
  Future<Json> kindle() async => {
    'from': 'cafe@example.com',
    'address': address,
  };

  @override
  Future<Json> setKindle(String address) async {
    if (address.isNotEmpty && !address.endsWith('@kindle.com')) {
      throw const AppError('It ends in @kindle.com.', status: 400);
    }
    this.address = address;
    return kindle();
  }

  @override
  Future<bool> sendToKindle(String id) async {
    if (refusal case final refusal?) throw AppError(refusal, status: 502);
    sent.add('$id to $address');
    return false;
  }
}

void main() {
  final book = Book({'id': 'b', 'title': 'Emma', 'format': 'epub'});

  Future<void> send(WidgetTester tester, _Api api) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => sendToKindle(context, api, book),
              child: const Text('Go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
  }

  testWidgets('asks for the address once, then sends', (tester) async {
    final api = _Api();
    await send(tester, api);
    expect(find.textContaining('Add cafe@example.com to'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'me@example.com');
    await tester.pump();
    await tester.tap(find.text('Save and send'));
    await tester.pumpAndSettle();
    expect(find.text('It ends in @kindle.com.'), findsOneWidget);
    expect(api.sent, isEmpty);

    await tester.enterText(find.byType(TextField), 'me@kindle.com');
    await tester.pump();
    await tester.tap(find.text('Save and send'));
    await tester.pumpAndSettle();
    expect(api.sent, ['b to me@kindle.com']);
    expect(find.textContaining('Sent to me@kindle.com'), findsOneWidget);
  });

  testWidgets('says what the mail server answered', (tester) async {
    final api = _Api(address: 'me@kindle.com')..refusal = 'Not sent: 550';
    await send(tester, api);
    expect(find.text('Not sent: 550'), findsOneWidget);
    await tester.tap(find.text('Change address'));
    await tester.pumpAndSettle();
    expect(find.text('me@kindle.com'), findsOneWidget);
  });
}
