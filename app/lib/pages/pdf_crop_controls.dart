import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../reader/pdf_crop.dart';
import '../reader/pdf_engine.dart';
import '../theme/paper_theme.dart';

/// Cropping a PDF's margins (B6.4): the switch in the reading settings, and
/// the way to the window that sets it by hand.
class PdfCropControls extends StatefulWidget {
  const PdfCropControls({super.key, required this.engine});

  final PdfEngine engine;

  @override
  State<PdfCropControls> createState() => _PdfCropControlsState();
}

class _PdfCropControlsState extends State<PdfCropControls> {
  bool _finding = false;
  bool _failed = false;

  Future<void> _find() async {
    setState(() {
      _finding = true;
      _failed = false;
    });
    try {
      await widget.engine.setCrop(await widget.engine.findCrop());
    } catch (_) {
      _failed = true;
    }
    if (mounted) setState(() => _finding = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.engine,
    builder: (context, _) {
      final c = context.colors;
      final crop = widget.engine.crop;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Crop the margins',
              style: PaperText.body.copyWith(color: c.ink),
            ),
            subtitle: Text(
              _finding
                  ? 'Finding the text…'
                  : _failed
                  ? 'The pages could not be read. Try again.'
                  : 'Text gets bigger. The file is not changed.',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
            value: crop?.on ?? false,
            onChanged: _finding
                ? null
                : (on) => unawaited(
                    crop == null
                        ? _find()
                        : widget.engine.setCrop(crop.copyWith(on: on)),
                  ),
          ),
          if (crop?.on ?? false)
            TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => PdfCropWindow(engine: widget.engine),
              ),
              child: const Text('Adjust the margins…'),
            ),
        ],
      );
    },
  );
}

/// Sets by hand what's shown of the odd and the even pages.
class PdfCropWindow extends StatefulWidget {
  const PdfCropWindow({super.key, required this.engine});

  final PdfEngine engine;

  @override
  State<PdfCropWindow> createState() => _PdfCropWindowState();
}

class _PdfCropWindowState extends State<PdfCropWindow> {
  late PdfCrop _crop = widget.engine.crop!;
  late final int _page = widget.engine.page;
  late bool _odd = _page.isOdd;
  ui.Image? _picture;
  int _drawn = 0;
  bool _finding = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_draw());
  }

  @override
  void dispose() {
    _picture?.dispose();
    super.dispose();
  }

  /// The page being read, or the one beside it on the other side.
  int get _sample => _page.isOdd == _odd
      ? _page
      : _page < widget.engine.pageCount
      ? _page + 1
      : _page - 1;

  Future<void> _draw() async {
    final page = _sample;
    try {
      final picture = (await widget.engine.pictures([page], 480)).first;
      if (picture == null || !mounted || page != _sample) return;
      ui.decodeImageFromPixels(
        picture.pixels,
        picture.width,
        picture.height,
        ui.PixelFormat.rgba8888,
        (image) {
          if (!mounted || page != _sample) return image.dispose();
          setState(() {
            _picture?.dispose();
            _picture = image;
            _drawn = page;
          });
        },
      );
    } catch (_) {
      // The frame can be set without the picture.
    }
  }

  /// While a slider moves only the frame does; the pages follow when it's let
  /// go.
  void _set(PdfCrop crop, {bool apply = true}) {
    setState(() => _crop = crop);
    if (apply) unawaited(widget.engine.setCrop(crop));
  }

  Future<void> _find() async {
    setState(() {
      _finding = true;
      _failed = false;
    });
    try {
      final found = await widget.engine.findCrop();
      if (mounted) _set(found);
    } catch (_) {
      _failed = true;
    }
    if (mounted) setState(() => _finding = false);
  }

  PdfCrop _with(PageBox box) =>
      _odd ? _crop.copyWith(odd: box) : _crop.copyWith(even: box);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final box = _crop.side(odd: _odd);
    final many = widget.engine.pageCount > 1;
    final caption = PaperText.caption.copyWith(color: c.textSecondary);
    final whole = _crop.whole;
    final picture = _picture;
    final preview = AspectRatio(
      aspectRatio: picture == null ? 0.7 : picture.width / picture.height,
      child: CustomPaint(
        foregroundPainter: _FramePainter(box, c.accent),
        child: picture != null && _drawn == _sample
            ? RawImage(image: picture, fit: BoxFit.fill)
            : const ColoredBox(color: Colors.white),
      ),
    );
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final side in PageSide.values) ...[
          Text(
            '${side.label}  ${(side.cut(box) * 100).toStringAsFixed(1)}%',
            style: PaperText.caption.copyWith(color: c.ink),
          ),
          Slider(
            value: side.cut(box).clamp(0.0, 1 - cropLeast),
            max: 1 - cropLeast,
            semanticFormatterCallback: (v) =>
                '${side.label}, ${(v * 100).toStringAsFixed(1)}% cut',
            onChanged: (v) => _set(_with(side.move(box, v)), apply: false),
            onChangeEnd: (v) => _set(_with(side.move(box, v))),
          ),
        ],
        if (whole.isNotEmpty)
          Text(
            whole.length == 1
                ? 'Page ${whole.first} is shown whole: a picture fills it.'
                : 'Pages ${whole.join(', ')} are shown whole: a picture fills '
                      'them.',
            style: caption,
          ),
        Wrap(
          spacing: PaperSpace.s8,
          children: [
            if (many)
              TextButton(
                onPressed: () => _set(_crop.copyWith(odd: box, even: box)),
                child: const Text('Use for all pages'),
              ),
            TextButton(
              onPressed: _finding ? null : _find,
              child: Text(
                _finding ? 'Finding the text…' : 'Find the text again',
              ),
            ),
          ],
        ),
        Text(
          _failed
              ? 'The pages could not be read. Try again.'
              : 'Only what you see changes, on this device. The file stays as '
                    'it is.',
          style: caption,
        ),
      ],
    );
    return AlertDialog(
      title: const Text('Crop the margins'),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (many)
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Odd pages')),
                    ButtonSegment(value: false, label: Text('Even pages')),
                  ],
                  selected: {_odd},
                  onSelectionChanged: (picked) {
                    setState(() => _odd = picked.first);
                    unawaited(_draw());
                  },
                ),
              const SizedBox(height: PaperSpace.s16),
              LayoutBuilder(
                builder: (context, constraints) => constraints.maxWidth > 480
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: preview),
                          const SizedBox(width: PaperSpace.s16),
                          Expanded(child: controls),
                        ],
                      )
                    : Column(
                        children: [
                          SizedBox(width: 220, child: preview),
                          const SizedBox(height: PaperSpace.s16),
                          controls,
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// What stays, framed, with the rest greyed.
class _FramePainter extends CustomPainter {
  const _FramePainter(this.box, this.colour);

  final PageBox box;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = Rect.fromLTRB(
      box.left * size.width,
      box.top * size.height,
      box.right * size.width,
      box.bottom * size.height,
    );
    canvas
      ..drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Offset.zero & size)
          ..addRect(frame),
        Paint()..color = const Color(0x73000000),
      )
      ..drawRect(
        frame,
        Paint()
          ..color = colour
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      old.box != box || old.colour != colour;
}
