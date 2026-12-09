import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/page_turns.dart';

/// Records what [turnSlides] decides, from inside a tree with [still] as
/// Reduce Motion.
Future<bool?> _slides(WidgetTester tester, PageTurn turn, bool still) async {
  bool? slides;
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(disableAnimations: still),
      child: Builder(
        builder: (context) {
          slides = turnSlides(context, turn);
          return const SizedBox();
        },
      ),
    ),
  );
  return slides;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a turn slides only when chosen and Reduce Motion is off', (
    tester,
  ) async {
    expect(await _slides(tester, PageTurn.slide, false), isTrue);
    expect(await _slides(tester, PageTurn.none, false), isFalse);
    expect(await _slides(tester, PageTurn.slide, true), isFalse);
    expect(await _slides(tester, PageTurn.none, true), isFalse);
    // Without a view to ask, the choice alone decides.
    expect(turnSlides(null, PageTurn.slide), isTrue);
    expect(turnSlides(null, PageTurn.none), isFalse);
  });

  testWidgets('an instant turn goes to the native view with animated false', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    // The platform views channel, so an Android surface can be built here.
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      return call.method == 'create' ? 0 : null;
    });
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('$readiumViewType:7'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      messenger.setMockMethodCallHandler(
        const MethodChannel('$readiumViewType:7'),
        null,
      );
    });

    final controller = PlatformViewsService.initSurfaceAndroidView(
      id: 7,
      viewType: readiumViewType,
      layoutDirection: TextDirection.ltr,
    );
    final key = GlobalKey();
    await tester.pumpWidget(
      SizedBox(
        key: key,
        width: 300,
        height: 400,
        child: AndroidViewSurface(
          controller: controller,
          gestureRecognizers: const {},
          hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        ),
      ),
    );

    expect(readiumViewId(key.currentContext!), 7);
    await turnReadium(
      FlutterReadium(),
      key.currentContext,
      forward: true,
      animated: false,
    );
    await turnReadium(
      FlutterReadium(),
      key.currentContext,
      forward: false,
      animated: false,
    );
    expect(calls.map((c) => (c.method, c.arguments)), [
      ('goForward', false),
      ('goBackward', false),
    ]);
  });

  testWidgets('no native view, no id', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(SizedBox(key: key));
    expect(readiumViewId(key.currentContext!), isNull);
  });
}
