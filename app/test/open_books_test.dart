// The ways in without a server (B11.3), and from other apps (B11.2).
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/incoming_files.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/server_discovery.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/connect_page.dart';
import 'package:monterrey/pages/device_shelf.dart';
import 'package:monterrey/pages/open_books.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/quote_drag.dart';

import 'downloads_test.dart' show FakeTransport;

const _fixtures = '../desktop/core/tests/fixtures';

class _Nobody implements ServerDiscovery {
  @override
  Stream<List<DiscoveredServer>> servers() => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('dev.monterrey/files');
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  late Directory root;
  late LocalLibrary local;
  late DeviceLibrary device;
  late Session session;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('open-books');
    local = LocalLibrary(root, NativeDatabase.memory());
    device = DeviceLibrary(local);
    session = Session(local, downloadTransport: FakeTransport());
  });
  tearDown(() async {
    device.dispose();
    session.dispose();
    await local.close();
    root.deleteSync(recursive: true);
  });

  Widget app(Widget home) =>
      MaterialApp(theme: buildPaperTheme(PaperTheme.day), home: home);

  testWidgets('first run offers a book beside a server, then its shelf', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await device.open();
      await device.downloads.ready; // its timer is a real one
    });
    await tester.pumpWidget(
      app(ConnectPage(session: session, device: device, discovery: _Nobody())),
    );
    await tester.pump(const Duration(seconds: 7));
    expect(find.text('Open a book'), findsOneWidget);
    expect(find.text('On this device'), findsNothing);

    await tester.runAsync(
      () => device.add('$_fixtures/epub3.epub', 'Book.epub'),
    );
    await tester.pump();
    expect(find.text('1 book'), findsOneWidget);
    await tester.tap(find.text('On this device'));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceShelfPage), findsOneWidget);
    expect(find.text('An EPUB 3 Fixture'), findsWidgets);
    expect(find.textContaining('stay on this device'), findsOneWidget);

    await tester.longPress(find.text('An EPUB 3 Fixture').last);
    await tester.pumpAndSettle();
    expect(find.text('Add to library'), findsNothing); // no server
    await tester.tap(find.text('Remove from this device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    // The database and files answer in real time.
    for (var i = 0; i < 40 && device.books.isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
    }
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing here yet'), findsOneWidget);
  });

  testWidgets('a file that can’t be opened says why', (tester) async {
    final file = File('${root.path}/notes.docx')..writeAsStringSync('x');
    late BuildContext context;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      takeIncoming(context, device, session, [
        IncomingFile(file.path, 'notes.docx', shared: true),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('not DOCX'), findsOneWidget);
    expect(file.existsSync(), isFalse, reason: 'the copy is cleared');
  });

  test('files that started the app, and later ones, arrive', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'ready'
          ? [
              {'path': '/a', 'name': 'A.epub', 'shared': false},
            ]
          : null,
    );
    final lots = <List<IncomingFile>>[];
    const files = IncomingFiles();
    await files.listen(lots.add);
    expect(lots.single.single.name, 'A.epub');
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('opened', [
          {'path': '/b', 'name': 'B.pdf', 'shared': true},
        ]),
      ),
      (_) {},
    );
    expect(lots.last.single.shared, isTrue);
    files.stop();
  });

  testWidgets('a held quote is dragged with its title and author', (
    tester,
  ) async {
    final dragged = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'drag') dragged.add(call.arguments);
      return null;
    });
    final book = Book({
      'id': 'b',
      'title': 'Emma',
      'format': 'epub',
      'authors': ['Jane Austen'],
    });
    Widget quote(bool ios) => app(
      Scaffold(
        body: QuoteDrag(
          quote: ' handsome, clever, and rich ',
          book: book,
          systemHolds: ios,
          child: const ListTile(title: Text('quote')),
        ),
      ),
    );
    const text = '“handsome, clever, and rich”\n— Jane Austen, Emma';
    await tester.pumpWidget(quote(false));
    await tester.tap(find.text('quote'));
    await tester.pump(const Duration(seconds: 1));
    expect(dragged, isEmpty);
    await tester.longPress(find.text('quote'));
    expect(dragged, [text]);
    dragged.clear();
    await tester.pumpWidget(quote(true));
    await tester.tap(find.text('quote'));
    expect(dragged, [text, null]);
  });
}
