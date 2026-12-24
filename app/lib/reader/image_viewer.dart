import 'package:material_ui/material_ui.dart';

/// A figure from the book, full screen, with pinch and double-tap zoom and
/// panning (PR-10). Closing it shows the page as it was.
Future<void> showBookImage(
  BuildContext context,
  ImageProvider image, {
  String? caption,
}) => Navigator.of(context).push(
  PageRouteBuilder<void>(
    opaque: true,
    barrierLabel: 'Figure',
    pageBuilder: (context, _, _) =>
        BookImageViewer(image: image, caption: caption),
    transitionsBuilder: (context, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  ),
);

class BookImageViewer extends StatefulWidget {
  const BookImageViewer({super.key, required this.image, this.caption});
  final ImageProvider image;
  final String? caption;

  @override
  State<BookImageViewer> createState() => _BookImageViewerState();
}

class _BookImageViewerState extends State<BookImageViewer>
    with SingleTickerProviderStateMixin {
  final _zoom = TransformationController();
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _tween;
  TapDownDetails? _doubleTap;

  static const _doubleTapScale = 2.5;

  @override
  void initState() {
    super.initState();
    _animation.addListener(() {
      if (_tween case final tween?) _zoom.value = tween.value;
    });
  }

  @override
  void dispose() {
    _animation.dispose();
    _zoom.dispose();
    super.dispose();
  }

  /// Double tap zooms in on the tapped spot, or back out.
  void _toggleZoom() {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.01;
    final Matrix4 end;
    if (zoomed) {
      end = Matrix4.identity();
    } else {
      final at = _doubleTap?.localPosition ?? Offset.zero;
      end = Matrix4.identity()
        ..translateByDouble(
          -at.dx * (_doubleTapScale - 1),
          -at.dy * (_doubleTapScale - 1),
          0,
          1,
        )
        ..scaleByDouble(_doubleTapScale, _doubleTapScale, 1, 1);
    }
    _tween = Matrix4Tween(
      begin: _zoom.value,
      end: end,
    ).animate(CurvedAnimation(parent: _animation, curve: Curves.easeOut));
    _animation.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final caption = widget.caption?.trim();
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onDoubleTapDown: (details) => _doubleTap = details,
              onDoubleTap: _toggleZoom,
              child: InteractiveViewer(
                transformationController: _zoom,
                minScale: 1,
                maxScale: 8,
                child: Center(
                  child: Semantics(
                    image: true,
                    label: caption?.isNotEmpty == true ? caption : 'Figure',
                    child: Image(
                      image: widget.image,
                      fit: BoxFit.contain,
                      // Figures are often small bitmaps: keep edges sharp
                      // when zoomed rather than smearing them.
                      filterQuality: FilterQuality.medium,
                      // Line art is often clear where the paper shows.
                      frameBuilder: (context, child, frame, _) => frame == null
                          ? child
                          : ColoredBox(color: Colors.white, child: child),
                      loadingBuilder: (context, child, progress) =>
                          progress == null
                          ? child
                          : const CircularProgressIndicator(),
                      errorBuilder: (context, _, _) => const Text(
                        'This image could not be opened.',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: AlignmentDirectional.topEnd,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.close),
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                ),
              ),
            ),
          ),
          if (caption != null && caption.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.6),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                  child: Text(
                    caption,
                    style: const TextStyle(color: Colors.white, height: 1.4),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
