import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/reading_settings.dart';
import '../data/session.dart';
import '../reader/comic_engine.dart';
import '../reader/epub_engine.dart';
import '../reader/pdf_engine.dart';
import '../reader/reader_brightness.dart';
import '../reader/spreads.dart';
import '../theme/paper_theme.dart';

/// Reading settings ("Aa", backlog R1): a sidebar beside the page on wide
/// screens, a bottom sheet otherwise. Changes apply live on the page and sync
/// to the user's other devices. Order, most used first: text size, font,
/// margins, page colour, page turns, Customize, Reset to defaults.
class ReadingSettingsSheet extends StatelessWidget {
  const ReadingSettingsSheet({
    super.key,
    required this.session,
    required this.appNight,
    this.comic,
    this.pdf,
    this.epub,
    this.onClose,
  });

  final Session session;

  /// Whether the app theme is dark (decides the Auto page palette).
  final bool appNight;

  /// Set when reading a comic: type options give way to page layout.
  final ComicEngine? comic;

  /// Set when reading a PDF: it's drawn as made, so only its layout is offered.
  final PdfEngine? pdf;

  /// Set when reading an EPUB: offers one page, two or Auto.
  final EpubEngine? epub;

  /// Shown as a sidebar when set: Done calls this instead of closing a sheet.
  final VoidCallback? onClose;

  bool get _sidebar => onClose != null;

  /// Whether the page-turn style applies to the open book (TAB-4): comics,
  /// and PDFs on Android, when their pages turn. EPUBs turn without the slide
  /// (Readium's taps in the text do), and so do iOS PDFs whatever Readium is
  /// asked (checked on the iPad Air simulator).
  bool get _turnsOnTap => switch ((comic, pdf)) {
    (final ComicEngine c, _) => c.tapTurns,
    (_, final PdfEngine p) => p.tapTurns && Platform.isAndroid,
    _ => false,
  };

  void _set(ReadingSettings s) => unawaited(session.setReading(s));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, ?comic, ?pdf, ?epub]),
    // Re-themed on every change, so the panel recolours with the page.
    builder: (context, _) => Theme(
      data: session.reading.theme(
        night: appNight,
        highContrast: MediaQuery.highContrastOf(context),
      ),
      child: Builder(builder: _panel),
    ),
  );

  /// Slide or None (TAB-4). Reduce Motion always turns without the slide.
  /// Brightness, the clock: settings of this phone or tablet's screen.
  bool get _device => Platform.isAndroid || Platform.isIOS;

  /// The reader's brightness for the page theme in use (TAB-7).
  Widget _brightness(PageTheme theme) => _Brightness(
    value: session.readerBrightness[theme],
    onChanged: (v) => unawaited(session.setReaderBrightness(theme, v)),
  );

  List<Widget> _pageTurn(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return [
      _Choice<PageTurn>(
        label: 'Page turn',
        value: still ? PageTurn.none : session.pageTurn,
        values: PageTurn.values,
        name: (t) => t.label,
        onChanged: still ? null : (t) => unawaited(session.setPageTurn(t)),
      ),
      if (still)
        Text(
          Platform.isIOS
              ? 'Pages turn without the slide while Reduce Motion is on.'
              : 'Pages turn without the slide while Remove animations is on.',
          style: PaperText.caption.copyWith(
            color: context.colors.textSecondary,
          ),
        ),
    ];
  }

  Widget _panel(BuildContext context) {
    final c = context.colors;
    final s = session.reading;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    // Fixed-layout pages are drawn as made: no type settings.
    final fixed = epub?.book.fixed ?? false;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_sidebar)
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: PaperSpace.s16),
              decoration: BoxDecoration(
                color: c.handle,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  'Reading settings',
                  style: PaperText.sheetTitle.copyWith(color: c.ink),
                ),
              ),
            ),
            TextButton(
              onPressed: onClose ?? () => Navigator.pop(context),
              child: Text(
                'Done',
                style: PaperText.nav.copyWith(color: c.accent),
              ),
            ),
          ],
        ),
        const SizedBox(height: PaperSpace.s16),
        if (comic == null && pdf == null && !fixed) ...[
          _SizeStepper(
            size: s.textSize(textScale),
            onChanged: (v) => _set(s.copyWith(textSize: v)),
          ),
          const SizedBox(height: PaperSpace.s16),
          _FontList(
            font: s.font,
            onChanged: (f) => _set(s.copyWith(font: f)),
          ),
          const SizedBox(height: PaperSpace.s16),
          _Margins(
            selected: s.margins,
            onSelected: (m) => _set(s.copyWith(margins: m)),
          ),
          const SizedBox(height: PaperSpace.s22),
        ],
        _Swatches(
          selected: s.pageTheme,
          night: appNight,
          onSelected: (t) => _set(s.copyWith(pageTheme: t)),
        ),
        const SizedBox(height: PaperSpace.s22),
        _Warmth(
          value: s.warmth,
          kelvin: s.kelvin,
          onChanged: (v) => _set(s.copyWith(warmth: v)),
        ),
        if (_device) ...[
          const SizedBox(height: PaperSpace.s8),
          _brightness(s.shownTheme(night: appNight)),
        ],
        const SizedBox(height: PaperSpace.s16),
        if (comic case final ComicEngine engine) ...[
          _Choice<ComicLayout>(
            label: 'Layout',
            value: engine.layout,
            values: ComicLayout.values,
            name: (l) => l.label,
            onChanged: engine.setLayout,
          ),
          _Choice<ComicDirection>(
            label: 'Reading direction',
            value: engine.direction,
            values: ComicDirection.values,
            name: (d) => d.label,
            onChanged: engine.setDirection,
          ),
          if (_turnsOnTap) ..._pageTurn(context),
        ] else if (pdf case final PdfEngine engine) ...[
          _Choice<PdfPageLayout>(
            label: 'Layout',
            value: engine.layout,
            values: PdfPageLayout.values,
            name: (l) => l.label,
            onChanged: engine.setLayout,
          ),
          if (_turnsOnTap) ..._pageTurn(context),
        ] else if (epub case final EpubEngine engine when fixed) ...[
          _Choice<PageChoice>(
            label: 'Pages',
            value: engine.pages,
            values: PageChoice.values,
            name: (p) => p.label,
            onChanged: engine.setPages,
          ),
          Text(
            engine.pages == PageChoice.auto
                ? 'Two pages side by side in landscape, on wide enough '
                      'screens. Pinch or double-tap to zoom.'
                : 'Pinch or double-tap to zoom.',
            style: PaperText.caption.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: PaperSpace.s8),
        ] else ...[
          _Segmented(
            labels: const ['Page turns', 'Scroll'],
            selected: s.layout.index,
            onSelected: (i) =>
                _set(s.copyWith(layout: ReadingLayout.values[i])),
          ),
          const SizedBox(height: PaperSpace.s8),
          if (epub case final EpubEngine engine
              when s.layout == ReadingLayout.paged) ...[
            _Choice<PageChoice>(
              label: 'Pages',
              value: engine.pages,
              values: PageChoice.values,
              name: (p) => p.label,
              onChanged: engine.setPages,
            ),
            if (engine.pages == PageChoice.auto)
              Text(
                'Two pages side by side in landscape, on wide enough screens.',
                style: PaperText.caption.copyWith(color: c.textSecondary),
              ),
            const SizedBox(height: PaperSpace.s8),
          ],
          _Advanced(settings: s, onChanged: _set),
        ],
        if (_device)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Clock and battery',
              style: PaperText.body.copyWith(color: c.ink),
            ),
            subtitle: Text(
              'In a corner of the page, with the controls hidden too.',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
            value: session.readerClock,
            onChanged: (v) => unawaited(session.setReaderClock(v)),
          ),
        const SizedBox(height: PaperSpace.s8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: s.isDefault ? null : () => _set(const ReadingSettings()),
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: const Text('Reset to defaults'),
          ),
        ),
      ],
    );
    if (_sidebar) {
      return Material(
        color: c.sheet,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: BorderDirectional(start: BorderSide(color: c.sheetBorder)),
          ),
          child: SafeArea(
            left: false,
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              label: 'Reading settings',
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 26),
                child: content,
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: c.sheet,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(PaperRadius.sheet),
        ),
        border: Border(top: BorderSide(color: c.sheetBorder)),
        boxShadow: context.paper.shadows.sheet.outer,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(26, 12, 26, 26),
          child: content,
        ),
      ),
    );
  }
}

/// Page palette swatches: "Aa" set on each palette, the chosen one ringed in accent.
class _Swatches extends StatelessWidget {
  const _Swatches({
    required this.selected,
    required this.night,
    required this.onSelected,
  });

  final PageTheme selected;
  final bool night;
  final ValueChanged<PageTheme> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        for (final (i, theme) in PageTheme.values.indexed) ...[
          if (i > 0) const SizedBox(width: PaperSpace.s10),
          Expanded(
            child: Semantics(
              button: true,
              selected: theme == selected,
              label: theme == PageTheme.auto
                  ? 'Auto page colour, follows the app theme'
                  : '${theme.label} page',
              child: GestureDetector(
                onTap: () => onSelected(theme),
                child: Column(
                  children: [
                    _swatch(theme, c),
                    const SizedBox(height: PaperSpace.s8),
                    ExcludeSemantics(
                      child: Text(
                        theme.label,
                        style:
                            (theme == selected
                                    ? PaperText.status
                                    : PaperText.small)
                                .copyWith(
                                  color: theme == selected
                                      ? c.accent
                                      : c.textSecondary,
                                ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _swatch(PageTheme theme, PaperColors c) {
    final palette = ReadingSettings(pageTheme: theme).palette(night: night);
    final aa = Text(
      'Aa',
      style: PaperText.listItem.copyWith(fontSize: 20, color: palette.ink),
    );
    return Container(
      height: 58,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.bg,
        borderRadius: BorderRadius.circular(PaperRadius.swatch),
        border: Border.all(color: c.line),
        boxShadow: theme == selected
            ? [BoxShadow(color: c.accent, spreadRadius: 2)]
            : null,
      ),
      alignment: Alignment.center,
      // Auto shows both palettes split diagonally.
      child: theme == PageTheme.auto
          ? Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: PaperColors.paper.bg),
                ClipPath(
                  clipper: _Diagonal(),
                  child: ColoredBox(color: PaperColors.paperNight.bg),
                ),
                Center(
                  child: Text(
                    'A',
                    style: PaperText.listItem.copyWith(
                      fontSize: 20,
                      color: PaperColors.paper.ink,
                    ),
                  ),
                ),
              ],
            )
          : aa,
    );
  }
}

class _Diagonal extends CustomClipper<Path> {
  @override
  Path getClip(Size size) => Path()
    ..moveTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height)
    ..close();

  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}

/// Warmth slider over the 1b gradient (cool → amber), labelled in Kelvin.
class _Warmth extends StatelessWidget {
  const _Warmth({
    required this.value,
    required this.kelvin,
    required this.onChanged,
  });

  final double value;
  final int kelvin;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Warmth',
                style: PaperText.label.copyWith(color: c.textSecondary),
              ),
            ),
            Text(
              value == 0 ? 'Off' : '${kelvin}K',
              style: PaperText.label.copyWith(color: c.textSecondary),
            ),
          ],
        ),
        SizedBox(
          height: 36,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                height: 6,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: const LinearGradient(colors: PaperWarmth.gradient),
                ),
              ),
              SliderTheme(
                data: SliderThemeData(
                  trackHeight: 6,
                  activeTrackColor: Colors.transparent,
                  inactiveTrackColor: Colors.transparent,
                  thumbColor: PaperColors.paper.bg,
                  overlayColor: c.accent.withValues(alpha: 0.12),
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 10,
                    elevation: 3,
                  ),
                ),
                child: Slider(
                  value: value,
                  semanticFormatterCallback: (v) =>
                      v == 0 ? 'Off' : '${(6500 - v * 4300).round()} Kelvin',
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Text size: small A · dots · large A. Tapping either side steps the size.
/// The reader's brightness: the screen's own, then a dark layer below its
/// lowest. Unset, it follows the system and sits where the system is.
class _Brightness extends StatelessWidget {
  const _Brightness({required this.value, required this.onChanged});

  final double? value;
  final ValueChanged<double?> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = PaperText.label.copyWith(color: c.textSecondary);
    final set = value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Brightness', style: label)),
            if (set != null)
              TextButton(
                onPressed: () => onChanged(null),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Use system'),
              ),
            Text(set == null ? 'System' : brightnessLabel(set), style: label),
          ],
        ),
        ValueListenableBuilder(
          valueListenable: ReaderBrightness.system,
          builder: (context, system, _) => Row(
            children: [
              Icon(Icons.brightness_low, size: 18, color: c.textTertiary),
              Expanded(
                child: SliderTheme(
                  // The unfilled part shows on every page theme.
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: c.accent,
                    inactiveTrackColor: c.line,
                    thumbColor: c.accent,
                  ),
                  child: Slider(
                    value: set ?? system ?? 1,
                    semanticFormatterCallback: brightnessLabel,
                    onChanged: onChanged,
                  ),
                ),
              ),
              Icon(Icons.brightness_high, size: 18, color: c.textTertiary),
            ],
          ),
        ),
        if (set != null && set < dimBelow)
          Text(
            'Dimmer than the screen goes on its own. Leaving the book puts it '
            'back.',
            style: PaperText.caption.copyWith(color: c.textSecondary),
          ),
      ],
    );
  }
}

class _SizeStepper extends StatelessWidget {
  const _SizeStepper({required this.size, required this.onChanged});

  final int size;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget step(String label, double fontSize, int to, String semantic) =>
        Semantics(
          button: true,
          label: semantic,
          enabled: to != size,
          child: InkResponse(
            onTap: to == size ? null : () => onChanged(to),
            radius: 24,
            child: SizedBox(
              width: 40,
              height: 50,
              child: Center(
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    style: PaperText.listItem.copyWith(
                      fontSize: fontSize,
                      color: c.ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: c.fillSubtle,
        borderRadius: BorderRadius.circular(PaperRadius.control),
      ),
      child: Row(
        children: [
          step(
            'A',
            15,
            (size - 1).clamp(0, ReadingSettings.textSizes - 1),
            'Smaller text',
          ),
          Expanded(
            child: Semantics(
              label: 'Text size ${size + 1} of ${ReadingSettings.textSizes}',
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < ReadingSettings.textSizes; i++)
                    Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i <= size ? c.accent : c.handle,
                      ),
                    ),
                ],
              ),
            ),
          ),
          step(
            'A',
            24,
            (size + 1).clamp(0, ReadingSettings.textSizes - 1),
            'Larger text',
          ),
        ],
      ),
    );
  }
}

/// Font menu; each option is shown in its own face.
/// The reading fonts as a list, each name drawn in its own typeface.
class _FontList extends StatelessWidget {
  const _FontList({required this.font, required this.onChanged});

  final ReadingFont font;
  final ValueChanged<ReadingFont> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ClipRRect(
      borderRadius: BorderRadius.circular(PaperRadius.control),
      child: ColoredBox(
        color: c.fillSubtle,
        child: Column(
          children: [
            for (final (i, f) in ReadingFont.values.indexed) ...[
              if (i > 0) Divider(height: 1, thickness: 1, color: c.line),
              Semantics(
                inMutuallyExclusiveGroup: true,
                checked: f == font,
                label: 'Font, ${f.label}',
                excludeSemantics: true,
                child: InkWell(
                  onTap: () => onChanged(f),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 46),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            f.label,
                            style: f.family == null
                                ? PaperText.body.copyWith(
                                    color: f == font ? c.accent : c.ink,
                                  )
                                : PaperText.listItem.copyWith(
                                    fontFamily: f.family,
                                    fontVariations: const [],
                                    fontSize: 18,
                                    color: f == font ? c.accent : c.ink,
                                  ),
                          ),
                        ),
                        if (f == font)
                          Icon(Icons.check, size: 18, color: c.accent),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Margins as three choices (backlog R2.3), each drawn as a page with lines.
class _Margins extends StatelessWidget {
  const _Margins({required this.selected, required this.onSelected});

  final MarginChoice selected;
  final ValueChanged<MarginChoice> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        for (final (i, m) in MarginChoice.values.indexed) ...[
          if (i > 0) const SizedBox(width: PaperSpace.s8),
          Expanded(
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: m == selected,
              label: '${m.label} margins',
              excludeSemantics: true,
              child: Material(
                color: m == selected ? c.accentSoft : c.fillSubtle,
                borderRadius: BorderRadius.circular(PaperRadius.control),
                child: InkWell(
                  borderRadius: BorderRadius.circular(PaperRadius.control),
                  onTap: () => onSelected(m),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      children: [
                        CustomPaint(
                          size: const Size(28, 34),
                          painter: _MarginIcon(
                            inset: switch (m) {
                              MarginChoice.narrow => 3,
                              MarginChoice.normal => 6,
                              MarginChoice.wide => 9,
                            },
                            color: m == selected ? c.accent : c.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          m.label,
                          style: PaperText.small.copyWith(
                            color: m == selected ? c.accent : c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _MarginIcon extends CustomPainter {
  _MarginIcon({required this.inset, required this.color});

  final double inset;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = Paint()
      ..color = color.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        const Radius.circular(3),
      ).deflate(0.5),
      frame,
    );
    final line = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final y in const [8.0, 13.0, 18.0, 23.0]) {
      canvas.drawLine(Offset(inset, y), Offset(size.width - inset, y), line);
    }
  }

  @override
  bool shouldRepaint(_MarginIcon old) =>
      old.inset != inset || old.color != color;
}

class _Segmented extends StatelessWidget {
  const _Segmented({
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        for (final (i, label) in labels.indexed) ...[
          if (i > 0) const SizedBox(width: PaperSpace.s8),
          Expanded(
            child: Semantics(
              button: true,
              selected: i == selected,
              child: GestureDetector(
                onTap: () => onSelected(i),
                child: Container(
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: i == selected ? c.accentSoft : c.fillSubtle,
                    borderRadius: BorderRadius.circular(PaperRadius.swatch),
                  ),
                  child: Text(
                    label,
                    style: PaperText.label.copyWith(
                      color: i == selected ? c.accent : c.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Advanced typography (S5.1.2): line height, margins, justification,
/// hyphenation and the publisher's own styles.
class _Advanced extends StatelessWidget {
  const _Advanced({required this.settings, required this.onChanged});

  final ReadingSettings settings;
  final ValueChanged<ReadingSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = settings;
    final label = PaperText.body.copyWith(color: c.ink);
    Widget toggle(
      String title,
      bool value,
      ReadingSettings Function(bool) apply,
    ) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(title, style: label),
      value: value,
      onChanged: (v) => onChanged(apply(v)),
    );
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: Text(
          'Customize',
          style: PaperText.label.copyWith(color: c.textSecondary),
        ),
        children: [
          Row(
            children: [
              SizedBox(width: 110, child: Text('Line spacing', style: label)),
              Expanded(
                child: Slider(
                  value: s.lineHeight,
                  min: 1.2,
                  max: 2.2,
                  divisions: 10,
                  label: s.lineHeight.toStringAsFixed(1),
                  onChanged: (v) => onChanged(
                    s.copyWith(lineHeight: double.parse(v.toStringAsFixed(2))),
                  ),
                ),
              ),
            ],
          ),
          toggle('Justify text', s.justify, (v) => s.copyWith(justify: v)),
          toggle('Hyphenation', s.hyphens, (v) => s.copyWith(hyphens: v)),
          toggle(
            'Book’s own styles',
            s.publisherStyles,
            (v) => s.copyWith(publisherStyles: v),
          ),
        ],
      ),
    );
  }
}

class _Choice<T> extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.value,
    required this.values,
    required this.name,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<T> values;
  final String Function(T) name;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final changed = onChanged;
    return ListTile(
      enabled: changed != null,
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: PaperText.body.copyWith(color: c.ink)),
      trailing: DropdownButton<T>(
        value: value,
        underline: const SizedBox.shrink(),
        items: [
          for (final v in values)
            DropdownMenuItem(value: v, child: Text(name(v))),
        ],
        onChanged: changed == null
            ? null
            : (v) {
                if (v != null) changed(v);
              },
      ),
    );
  }
}
