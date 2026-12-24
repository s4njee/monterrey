import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/page_schedule.dart';
import '../data/reading_defaults.g.dart';
import '../data/reading_settings.dart';
import '../data/server_fonts.dart';
import '../data/session.dart';
import '../reader/comic_engine.dart';
import '../reader/epub_engine.dart';
import '../reader/pdf_engine.dart';
import '../reader/tap_zones.dart';
import '../reader/reader_brightness.dart';
import '../reader/reading_aids.dart';
import '../reader/spreads.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'page_colour_controls.dart';
import 'pdf_crop_controls.dart';
import 'reader_side_panel.dart';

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
  /// and PDFs on Android, when their pages turn. iOS PDFs turn without the slide
  /// whatever Readium is asked (checked on the iPad Air simulator). EPUBs have
  /// theirs with their layout (B3.12).
  bool get _turnsOnTap => switch ((comic, pdf)) {
    (final ComicEngine c, _) => c.tapTurns,
    (_, final PdfEngine p) => p.tapTurns && Platform.isAndroid,
    _ => false,
  };

  /// Whether a tap at a side turns the open book's page, or could.
  bool get _paged =>
      (comic?.tapTurns ?? false) ||
      (pdf?.tapTurns ?? false) ||
      (epub?.tapTurns ?? false);

  void _set(ReadingSettings s) => unawaited(session.setReadingHere(s));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      session,
      ServerFonts.instance,
      ?comic,
      ?pdf,
      ?epub,
    ]),
    // Re-themed on every change, so the panel recolours with the page.
    builder: (context, _) => Theme(
      data: session.readingNow.theme(
        night: appNight,
        highContrast: MediaQuery.highContrastOf(context),
        accent: session.accent,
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

  /// Brightness, contrast, sharpness and greyscale for this comic (B8.10).
  List<Widget> _picture(BuildContext context, ComicEngine engine) {
    final c = context.colors;
    final look = engine.look;
    Widget slider(String label, int value, PageLook Function(int) change) =>
        Row(
          children: [
            SizedBox(
              width: 96,
              child: Text(label, style: PaperText.body.copyWith(color: c.ink)),
            ),
            Expanded(
              child: Slider(
                key: ValueKey('look-${label.toLowerCase()}'),
                min: -50,
                max: 50,
                divisions: 20,
                value: value.toDouble(),
                label: '${value > 0 ? '+' : ''}$value%',
                semanticFormatterCallback: (v) =>
                    '$label ${v > 0 ? '+' : ''}${v.round()}%',
                onChanged: (v) => engine.setLook(change(v.round())),
              ),
            ),
          ],
        );
    return [
      slider(
        'Brightness',
        look.brightness,
        (v) => look.copyWith(brightness: v),
      ),
      slider('Contrast', look.contrast, (v) => look.copyWith(contrast: v)),
      _Choice<int>(
        label: 'Sharpness',
        value: look.sharpness,
        values: const [0, 1, 2, 3],
        name: (v) => PageLook.sharpnessLabels[v],
        onChanged: (v) => engine.setLook(look.copyWith(sharpness: v)),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text('Greyscale', style: PaperText.body.copyWith(color: c.ink)),
        value: look.greyscale,
        onChanged: (v) => engine.setLook(look.copyWith(greyscale: v)),
      ),
      if (!look.isPlain)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => engine.setLook(PageLook.plain),
            child: const Text('Reset picture'),
          ),
        ),
    ];
  }

  /// How pages turn (TAB-4, B3.12). Reduce Motion never slides, and an e-ink
  /// screen shows nothing between two pages.
  List<Widget> _pageTurn(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final chosen = epub == null ? session.pageTurn : session.epubTurn;
    return [
      _Choice<PageTurn>(
        label: 'Page turn',
        value: session.eInk || (still && chosen == PageTurn.slide)
            ? PageTurn.none
            : chosen,
        values: [
          for (final turn in PageTurn.values)
            if (!still || turn != PageTurn.slide) turn,
        ],
        name: (t) => t.label,
        onChanged: session.eInk
            ? null
            : (t) => unawaited(session.setPageTurn(t)),
      ),
      if (still && !session.eInk)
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

  /// The reading ruler, for text that reflows (B3.11).
  List<Widget> _ruler(BuildContext context) => [
    _Choice<int>(
      label: 'Reading ruler',
      value: session.rulerLines,
      values: [for (var n = 0; n <= ReadingAids.rulerMost; n++) n],
      name: (n) => switch (n) {
        0 => 'Off',
        1 => '1 line',
        _ => '$n lines',
      },
      onChanged: (n) => unawaited(session.setRulerLines(n)),
    ),
    if (session.rulerLines > 0)
      Text(
        'The rest of the page is dimmed. Tap a line to move the ruler there, '
        'or use a keyboard’s up and down keys.',
        style: PaperText.caption.copyWith(color: context.colors.textSecondary),
      ),
  ];

  /// Scrolling by itself, where pages scroll (B3.11).
  Widget _autoScroll(BuildContext context) => SwitchListTile(
    key: const ValueKey('auto-scroll'),
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(
      'Automatic scrolling',
      style: PaperText.body.copyWith(color: context.colors.ink),
    ),
    subtitle: Text(
      'Start, pause and change the speed at the bottom of the page.',
      style: PaperText.caption.copyWith(color: context.colors.textSecondary),
    ),
    value: session.autoScroll,
    onChanged: (v) => unawaited(session.setAutoScroll(v)),
  );

  Widget _panel(BuildContext context) {
    final c = context.colors;
    final s = session.readingHere;
    final own = session.ownReading;
    // A schedule sets the page colour and warmth (B3.8), except a book's own.
    final scheduled = s.themeSchedule != null && own == null;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    // Fixed-layout pages are drawn as made: no type settings.
    final fixed = epub?.book.fixed ?? false;
    // Uploaded fonts the open book can be read in (B3.9).
    final serverFonts = epub?.serverFonts ?? ServerFonts.instance.servable;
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
            PanelDone(onClose: onClose),
          ],
        ),
        const SizedBox(height: PaperSpace.s8),
        SwitchListTile(
          key: const ValueKey('book-only'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            'Use for this book only',
            style: PaperText.body.copyWith(color: c.ink),
          ),
          subtitle: own == null
              ? null
              : Text(
                  'Changes stay with this book, on all your devices. Other '
                  'books keep your settings.',
                  style: PaperText.caption.copyWith(color: c.textSecondary),
                ),
          value: own != null,
          onChanged: (on) async {
            if (on ||
                await confirmReset(context, own!.chosenCount, book: true)) {
              await session.keepOwnReading(on ? const ReadingSettings() : null);
            }
          },
        ),
        const SizedBox(height: PaperSpace.s8),
        if (comic == null && pdf == null && !fixed) ...[
          _SizeStepper(
            size: s.textSize(textScale),
            onChanged: (v) => _set(s.copyWith(textSize: v)),
          ),
          const SizedBox(height: PaperSpace.s16),
          ReadingFontList(
            font: s.font,
            ownFont: epub?.namesFont ?? true,
            onChanged: (f) => _set(s.copyWith(font: f)),
            serverFonts: serverFonts,
            serverFont: serverFonts.any((f) => f.id == s.serverFont)
                ? s.serverFont
                : null,
            onServerFont: (id) => _set(s.withServerFont(id)),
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
          colors: s.pageColors,
          onSelected: scheduled ? null : (t) => _set(s.copyWith(pageTheme: t)),
        ),
        const SizedBox(height: PaperSpace.s22),
        _Warmth(
          value: s.warmth,
          kelvin: s.kelvin,
          onChanged: scheduled ? null : (v) => _set(s.copyWith(warmth: v)),
        ),
        if (scheduled)
          Text(
            'Your schedule sets the page colour and warmth by time of day.',
            style: PaperText.caption.copyWith(color: c.textSecondary),
          ),
        if (_device) ...[
          const SizedBox(height: PaperSpace.s8),
          _brightness(session.readingNow.shownTheme(night: appNight)),
        ],
        ListTile(
          key: const ValueKey('page-colours'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(
            'Custom colours and schedule',
            style: PaperText.body.copyWith(color: c.ink),
          ),
          trailing: Icon(Icons.chevron_right, color: c.textSecondary),
          onTap: () => unawaited(
            showPageColours(context, session: session, appNight: appNight),
          ),
        ),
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
          if (engine.mode != ComicLayout.scroll)
            _Choice<ComicFit>(
              label: 'Page fit',
              value: engine.fit,
              values: ComicFit.values,
              name: (f) => f.label,
              onChanged: engine.setFit,
            ),
          if (engine.mode != ComicLayout.scroll)
            _Choice<WidePages>(
              label: 'Wide pages',
              value: engine.wide,
              values: WidePages.values,
              name: (w) => w.label,
              onChanged: engine.setWide,
            ),
          if (engine.mode != ComicLayout.scroll &&
              (engine.paired || engine.shifts.isNotEmpty))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                engine.shifts.contains(engine.current)
                    ? 'Pairs shifted from here'
                    : 'Pages out of step?',
                style: PaperText.body.copyWith(color: c.ink),
              ),
              trailing: TextButton(
                onPressed: engine.paired ? engine.toggleShift : null,
                child: Text(
                  engine.shifts.contains(engine.current)
                      ? 'Undo the shift'
                      : 'Shift by one page',
                ),
              ),
            ),
          if (engine.mode == ComicLayout.scroll)
            _Choice<int>(
              label: 'Strip width',
              value: stripWidth(
                engine.strip,
                spreadWindow(MediaQuery.sizeOf(context)),
              ),
              values: stripWidths,
              name: (w) => w == 100 ? 'All' : '$w%',
              onChanged: engine.setStrip,
            ),
          _Choice<ComicBackground>(
            label: 'Background',
            value: engine.background,
            values: ComicBackground.values,
            name: (b) => b.label,
            onChanged: (b) => engine.setFraming(background: b),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Trim borders',
              style: PaperText.body.copyWith(color: c.ink),
            ),
            subtitle: Text(
              'Hides plain white or black margins. The file is not changed.',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
            value: engine.trim,
            onChanged: (v) => engine.setFraming(trim: v),
          ),
          if (engine.mode != ComicLayout.scroll)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(
                'Panel by panel',
                style: PaperText.body.copyWith(color: c.ink),
              ),
              subtitle: Text(
                'Each tap moves to the next panel. A page without clear '
                'panels shows whole.',
                style: PaperText.caption.copyWith(color: c.textSecondary),
              ),
              value: engine.panelMode,
              onChanged: engine.setPanelMode,
            ),
          ..._picture(context, engine),
          if (_turnsOnTap) ..._pageTurn(context),
          if (engine.rolls) _autoScroll(context),
        ] else if (pdf case final PdfEngine engine) ...[
          _Choice<PdfPageLayout>(
            label: 'Layout',
            value: engine.layout,
            values: PdfPageLayout.values,
            name: (l) => l.label,
            onChanged: engine.setLayout,
          ),
          if (engine.fits)
            _Choice<PdfPageFit>(
              label: 'Page fit',
              value: engine.fit,
              values: PdfPageFit.values,
              name: (f) => f.label,
              onChanged: engine.setFit,
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Dark pages',
              style: PaperText.body.copyWith(color: c.ink),
            ),
            subtitle: Text(
              'With a dark page colour, PDF pages turn dark too. Figures keep '
              'their hues.',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
            value: s.darkPdf,
            onChanged: (v) => _set(s.copyWith(darkPdf: v)),
          ),
          PdfCropControls(engine: engine),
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
          ..._pageTurn(context),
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
            ..._pageTurn(context),
            const SizedBox(height: PaperSpace.s8),
          ],
          if (epub != null && s.layout == ReadingLayout.scroll)
            _autoScroll(context),
          if (epub != null) ..._ruler(context),
          ReadingCustomize(settings: s, onChanged: _set),
          ReadingPresetList(settings: s, onChanged: _set),
          BoldTextSwitch(
            value: session.followBoldText,
            onChanged: (v) => unawaited(session.setFollowBoldText(v)),
          ),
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
        if (_paged) ...[
          _Choice<TapZones>(
            label: 'Tap the sides to',
            value: session.tapZones,
            values: TapZones.values,
            name: (z) => z.label,
            onChanged: (z) => unawaited(session.setTapZones(z)),
          ),
          Text(
            session.tapZones.note,
            style: PaperText.caption.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: PaperSpace.s8),
        ],
        if (Platform.isAndroid)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              'Volume buttons turn pages',
              style: PaperText.body.copyWith(color: c.ink),
            ),
            subtitle: Text(
              'While a book is open. Down turns forward.',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
            value: session.volumeTurns,
            onChanged: (v) => unawaited(session.setVolumeTurns(v)),
          ),
        const SizedBox(height: PaperSpace.s8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: (own ?? s).isDefault
                ? null
                : () async {
                    if (!await confirmReset(
                      context,
                      (own ?? s).chosenCount,
                      book: own != null,
                    )) {
                      return;
                    }
                    own == null
                        ? _set(const ReadingSettings())
                        : await session.keepOwnReading(const ReadingSettings());
                  },
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: Text(
              own == null ? 'Reset to defaults' : 'Reset to your settings',
            ),
          ),
        ),
      ],
    );
    if (_sidebar) {
      return ReaderSidePanel(
        label: 'Reading settings',
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 26),
          child: content,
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
        // For what a touch draws, over the surface above.
        child: Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(26, 12, 26, 26),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// Page palette swatches: "Aa" set on each palette, the chosen one ringed in accent.
/// Choices side by side, or three to a row when text is large (B15.2).
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.gap, required this.children});

  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final across = MediaQuery.textScalerOf(context).scale(1) > 1.3
        ? 3
        : children.length;
    return LayoutBuilder(
      builder: (context, box) => Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children)
            SizedBox(
              // A hair less, so that rounding never moves the last one down.
              width: (box.maxWidth - gap * (across - 1)) / across - 0.01,
              child: child,
            ),
        ],
      ),
    );
  }
}

class _Swatches extends StatelessWidget {
  const _Swatches({
    required this.selected,
    required this.night,
    required this.colors,
    required this.onSelected,
  });

  final PageTheme selected;
  final bool night;
  final PageColors colors;

  /// Null while a schedule sets the page colour.
  final ValueChanged<PageTheme>? onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return _ChoiceRow(
      gap: PaperSpace.s10,
      children: [
        for (final theme in PageTheme.values)
          Semantics(
            button: true,
            selected: theme == selected,
            label: theme == PageTheme.auto
                ? 'Auto page colour, follows the app theme'
                : '${theme.label} page',
            enabled: onSelected != null,
            child: GestureDetector(
              onTap: onSelected == null ? null : () => onSelected!(theme),
              child: Column(
                children: [
                  _swatch(theme, c),
                  const SizedBox(height: PaperSpace.s8),
                  ExcludeSemantics(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        theme.label,
                        maxLines: 1,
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
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _swatch(PageTheme theme, PaperColors c) {
    final palette = ReadingSettings(
      pageTheme: theme,
      pageColors: colors,
    ).palette(night: night);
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

  /// Null while a schedule sets the warmth.
  final ValueChanged<double>? onChanged;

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
                    // Drawn as a picture of small and large text.
                    textScaler: TextScaler.noScaling,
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
class ReadingFontList extends StatelessWidget {
  const ReadingFontList({
    super.key,
    required this.font,
    required this.onChanged,
    this.ownFont = true,
    this.serverFonts = const [],
    this.serverFont,
    this.onServerFont,
  });

  final ReadingFont font;
  final ValueChanged<ReadingFont> onChanged;

  /// Fonts an admin uploaded, kept on this device (B3.9), after the bundled
  /// ones; [serverFont] is the chosen one's id.
  final List<ServerFont> serverFonts;
  final String? serverFont;
  final ValueChanged<String>? onServerFont;

  /// False when the book names no font: Book's own is greyed out, with the
  /// reason (B3.1).
  final bool ownFont;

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
              if (f == ReadingFont.publisher && !ownFont)
                Semantics(
                  inMutuallyExclusiveGroup: true,
                  checked: f == font,
                  enabled: false,
                  label: 'Font, ${f.label}. $noBookFont',
                  excludeSemantics: true,
                  child: Container(
                    key: const ValueKey('font-publisher-off'),
                    constraints: const BoxConstraints(minHeight: 46),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    alignment: Alignment.centerLeft,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.label,
                          style: PaperText.body.copyWith(color: c.textFaint),
                        ),
                        Text(
                          noBookFont,
                          style: PaperText.caption.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Semantics(
                  inMutuallyExclusiveGroup: true,
                  checked: f == font && serverFont == null,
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
                                      color: f == font && serverFont == null
                                          ? c.accent
                                          : c.ink,
                                    )
                                  : PaperText.listItem.copyWith(
                                      fontFamily: f.family,
                                      fontVariations: const [],
                                      fontSize: 18,
                                      color: f == font && serverFont == null
                                          ? c.accent
                                          : c.ink,
                                    ),
                            ),
                          ),
                          if (f == font && serverFont == null)
                            Icon(Icons.check, size: 18, color: c.accent),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
            for (final f in serverFonts) ...[
              Divider(height: 1, thickness: 1, color: c.line),
              Semantics(
                inMutuallyExclusiveGroup: true,
                checked: f.id == serverFont,
                label: 'Font, ${f.family}',
                excludeSemantics: true,
                child: InkWell(
                  key: ValueKey('font-server-${f.id}'),
                  onTap: () => onServerFont?.call(f.id),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 46),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            f.family,
                            style: PaperText.listItem.copyWith(
                              // Flutter can't draw WOFF2: its name shows in
                              // the app's own face.
                              fontFamily: f.format == 'woff2'
                                  ? null
                                  : f.cssFamily,
                              fontVariations: const [],
                              fontSize: 18,
                              color: f.id == serverFont ? c.accent : c.ink,
                            ),
                          ),
                        ),
                        if (f.id == serverFont)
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
    return _ChoiceRow(
      gap: PaperSpace.s8,
      children: [
        for (final m in MarginChoice.values)
          Semantics(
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
                            MarginChoice.minimal => 1,
                            MarginChoice.slim => 2,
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
/// Asks before a reset that would change more than three choices (B3.2).
Future<bool> confirmReset(
  BuildContext context,
  int chosen, {
  bool book = false,
}) async {
  if (chosen <= ReadingSettings.resetAsksAbove) return true;
  final reset = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(book ? 'Reset to your settings?' : 'Reset to defaults?'),
      content: Text(
        book
            ? 'This resets this book’s $chosen settings to yours.'
            : 'This resets $chosen reading settings to their defaults.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(book ? 'Keep this book’s' : 'Keep my settings'),
        ),
        TextButton(
          key: const ValueKey('confirm-reset'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Reset'),
        ),
      ],
    ),
  );
  return reset ?? false;
}

/// The named presets (B3.2), shared with the web: each sets its values, which
/// then sync like any other choice.
class ReadingPresetList extends StatelessWidget {
  const ReadingPresetList({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  final ReadingSettings settings;
  final ValueChanged<ReadingSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: PaperSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Presets',
            style: PaperText.label.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: PaperSpace.s8),
          Wrap(
            spacing: PaperSpace.s8,
            runSpacing: PaperSpace.s8,
            children: [
              for (final preset in ReadingDefaults.presets)
                ActionChip(
                  key: ValueKey('preset-${preset.id}'),
                  label: Text(preset.name),
                  onPressed: () =>
                      onChanged(settings.withPreset(preset.values)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Follows the system's Bold Text with a bolder weight of the same font
/// (B3.2). On this device only.
class BoldTextSwitch extends StatelessWidget {
  const BoldTextSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final name = Platform.isIOS ? 'Bold Text' : 'Bold text';
    final on = MediaQuery.boldTextOf(context);
    return SwitchListTile(
      key: const ValueKey('follow-bold-text'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text('Follow $name', style: PaperText.body.copyWith(color: c.ink)),
      subtitle: Text(
        on
            ? '$name is on, so books use a bolder weight of the font.'
            : 'Books use a bolder weight of the font when $name is on in '
                  'Settings.',
        style: PaperText.caption.copyWith(color: c.textSecondary),
      ),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// Line spacing, alignment, hyphenation, the book's own styles and spacing.
class ReadingCustomize extends StatelessWidget {
  const ReadingCustomize({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  final ReadingSettings settings;
  final ValueChanged<ReadingSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = settings;
    final label = PaperText.body.copyWith(color: c.ink);
    Widget spacing(
      String title,
      double value,
      double max,
      int divisions,
      ReadingSettings Function(double) apply,
    ) {
      final shown = value > 0 ? '${value.toStringAsFixed(2)} em' : 'Book’s own';
      return Row(
        children: [
          SizedBox(width: 110, child: Text(title, style: label)),
          Expanded(
            child: Semantics(
              value: shown,
              child: Slider(
                key: ValueKey('spacing-$title'),
                value: value,
                max: max,
                divisions: divisions,
                label: shown,
                onChanged: (v) =>
                    onChanged(apply(double.parse(v.toStringAsFixed(2)))),
              ),
            ),
          ),
        ],
      );
    }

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
          spacing(
            'Paragraph spacing',
            s.paragraphSpacing,
            ReadingDefaults.paragraphSpacingMax,
            20,
            (v) => s.copyWith(paragraphSpacing: v),
          ),
          spacing(
            'Letter spacing',
            s.letterSpacing,
            ReadingDefaults.letterSpacingMax,
            15,
            (v) => s.copyWith(letterSpacing: v),
          ),
          spacing(
            'Word spacing',
            s.wordSpacing,
            ReadingDefaults.wordSpacingMax,
            15,
            (v) => s.copyWith(wordSpacing: v),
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
    return SettingTile(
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
