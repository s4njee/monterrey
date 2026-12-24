import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:material_ui/material_ui.dart';

import '../data/reading_settings.dart';

export '../data/reading_settings.dart' show PageTurn;

/// The default for engines made without a setting (tests, previews).
PageTurn slidingTurns() => PageTurn.slide;
PageTurn instantTurns() => PageTurn.none;
int noRuler() => 0;

/// Whether a turn slides: the reader's choice, unless Reduce Motion (iOS) or
/// Remove animations (Android) is on, which always turns without it.
bool turnSlides(BuildContext? context, PageTurn choice) =>
    choice == PageTurn.slide &&
    !(context != null && MediaQuery.disableAnimationsOf(context));

/// Turns a Readium page (EPUB, PDF), with or without the slide.
///
/// flutter_readium 0.10.1 always asks its native navigator for an animated
/// turn: `FlutterReadium.goForward` takes no flag, and the reader widget drops
/// the one it's given. The native side reads one (`goForward` with a bool on
/// the reader view's channel, on Android and iOS), so an instant turn is sent
/// there directly. [view] is a context at or above the `ReadiumReaderWidget`;
/// without it, or if its native view can't be found, the turn slides.
///
/// Readium's own taps inside an EPUB's text (and on iOS PDFs) never slide: its
/// `DirectionalNavigationAdapter` defaults to an instant turn. For an EPUB that
/// slides or fades, aids.js holds those taps for the app (B3.12).
Future<void> turnReadium(
  FlutterReadium readium,
  BuildContext? view, {
  required bool forward,
  required bool animated,
}) async {
  final id = animated || view == null ? null : readiumViewId(view);
  if (id == null) {
    return forward ? readium.goForward() : readium.goBackward();
  }
  await MethodChannel('$readiumViewType:$id')
      .invokeMethod<void>(forward ? 'goForward' : 'goBackward', false);
}

/// flutter_readium's platform view type; its channels are named after it.
const readiumViewType = 'dk.nota.flutter_readium/ReadiumReaderWidget';

/// The id of the first native view at or under [context]: an Android surface
/// (hybrid or texture composition) or an iOS `UiKitView`.
int? readiumViewId(BuildContext context) {
  int? id;
  void visit(Element element) {
    if (id != null) return;
    final widget = element.widget;
    if (widget is AndroidViewSurface) {
      id = widget.controller.viewId;
      return;
    }
    if (element is RenderObjectElement) {
      final render = element.renderObject;
      if (render is RenderUiKitView) {
        id = render.viewController.id;
        return;
      }
      if (render is RenderAndroidView) {
        id = render.controller.viewId;
        return;
      }
    }
    element.visitChildren(visit);
  }

  if (context is Element) visit(context);
  return id;
}
