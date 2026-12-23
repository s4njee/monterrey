// The Continue reading widget (B12.7): what it's told, and what a tap opens.
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/home_widget.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';

import 'downloads_test.dart' show FakeTransport;

const _fixtures = '../desktop/core/tests/fixtures';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('dev.monterrey/widget');

  late Directory root;
  late LocalLibrary local;
  late DeviceLibrary device;
  late Session session;
  late List<Object?> told;
  String? tapped;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('home-widget');
    local = LocalLibrary(root, NativeDatabase.memory());
    device = DeviceLibrary(local);
    session = Session(local, downloadTransport: FakeTransport());
    told = [];
    tapped = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'show') told.add(call.arguments);
      return call.method == 'ready' ? tapped : null;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    device.dispose();
    session.dispose();
    await local.close();
    root.deleteSync(recursive: true);
  });

  test(
    'shows the book being read, its place, and nothing afterwards',
    () async {
      await device.open();
      final widget = HomeWidget()..follow([session, device]);
      final book = await device.add('$_fixtures/epub3.epub', 'Book.epub');

      // The library is still loading: what the widget shows stays.
      await widget.placeChanged();
      expect(told, isEmpty);

      await device.markOpened(book);
      await pumpEventQueue();
      expect(told, hasLength(1));
      expect(told.single, containsPair('book', book.id));
      expect(told.single, containsPair('title', 'An EPUB 3 Fixture'));
      expect(told.single, containsPair('percent', 0));

      await device.savePosition(device.account, book.id, const {}, 0.42);
      await widget.placeChanged();
      await widget.placeChanged(); // told once
      expect(told, hasLength(2));
      expect(told.last, containsPair('percent', 42));

      // The server's library has nothing to go on with; this device's stays.
      session.continueReading.value = null;
      await pumpEventQueue();
      expect(told, hasLength(2));

      device.continueReading.value = null;
      await pumpEventQueue();
      expect(told, hasLength(3));
      expect(told.last, isNull);
    },
  );

  test('is cleared when the library has nothing to go on with', () async {
    HomeWidget().follow([session, device]);
    session.continueReading.value = null;
    await pumpEventQueue();
    expect(told, [null]);
  });

  test('follows the book opened last, from either place', () async {
    HomeWidget().follow([session, device]);
    device.continueReading.value = Book({'id': 'a', 'title': 'Here'});
    await pumpEventQueue();
    session.continueReading.value = Book({'id': 'b', 'title': 'There'});
    await pumpEventQueue();
    expect([for (final t in told) (t! as Map)['book']], ['a', 'b']);
  });

  test('never shows a private book', () async {
    HomeWidget().follow([session, device]);
    session.private
      ..on = true
      ..libraries = {2};
    session.continueReading.value = Book({'id': 'a', 'title': 'Open'});
    await pumpEventQueue();
    session.continueReading.value = Book({'id': 'b', 'libraryId': 2});
    await pumpEventQueue();
    expect(told.last, isNull);
    // One made private while it's on show goes.
    session.continueReading.value = Book({'id': 'a', 'title': 'Open'});
    await pumpEventQueue();
    expect(told.last, isNotNull);
    session.private
      ..books = {'a'}
      ..notifyListeners();
    await pumpEventQueue();
    expect(told.last, isNull);
  });

  test('a tap opens its book, also one that started the app', () async {
    tapped = 'first';
    final opened = <String>[];
    final widget = HomeWidget();
    await widget.listen(opened.add);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('open', 'second')),
      (_) {},
    );
    expect(opened, ['first', 'second']);
    widget.stop();
  });
}
