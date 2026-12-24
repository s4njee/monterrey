import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/continue_reading_card.dart';
import '../ui/paper_widgets.dart';

/// Debug-only screen that lays out the Paper building blocks with the mockup's
/// sample data, for visual QA against design/paper-handoff in both themes.
class WidgetGallery extends StatefulWidget {
  const WidgetGallery({super.key, required this.themeMode});

  final ValueNotifier<ThemeMode> themeMode;

  @override
  State<WidgetGallery> createState() => _WidgetGalleryState();
}

const _shelf = [
  ('Persuasion', 'Jane Austen', 1.0),
  ('Moby-Dick', 'Herman Melville', 0.12),
  ('Walden', 'H. D. Thoreau', 0.61),
  ('Jane Eyre', 'Charlotte Brontë', 0.0),
  ('The Age of Innocence', 'Edith Wharton', 0.88),
  ('North and South', 'Elizabeth Gaskell', 0.0),
  ('Bleak House', 'Charles Dickens', 0.27),
  ('My Ántonia', 'Willa Cather', 0.0),
];

const _contents = [
  ('Prelude', 'Read'),
  ('Book I · Miss Brooke', 'Read'),
  ('Book II · Old and Young', 'Ch. 11 · now'),
  ('Book III · Waiting for Death', '58 pp.'),
  ('Book IV · Three Love Problems', '96 pp.'),
];

class _WidgetGalleryState extends State<WidgetGallery> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final compact =
        MediaQuery.sizeOf(context).width < PaperLayout.compactBreakpoint;
    final gutter = compact ? 20.0 : PaperSpace.gutterPage;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: gutter,
            vertical: PaperSpace.s28,
          ),
          children: [
            // Library header
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text(
                    'Library',
                    style: PaperText.screenTitle.copyWith(color: c.ink),
                  ),
                ),
                const CircleIconButton(icon: Icons.search, tooltip: 'Search'),
                const SizedBox(width: PaperSpace.s10),
                const Avatar(initial: 'A'),
              ],
            ),
            const SizedBox(height: PaperSpace.s22),
            // They scroll in the library too, where a phone is too narrow for them.
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: PaperTabs(
                labels: const [
                  'Reading',
                  'Want to read',
                  'Finished',
                  'Collections',
                ],
                selected: _tab,
                onSelected: (i) => setState(() => _tab = i),
              ),
            ),
            const SizedBox(height: PaperSpace.s28),
            const ContinueReadingCard(
              title: 'Middlemarch',
              author: 'George Eliot',
              meta: 'Book II · Chapter 11 · 23 min left in chapter',
              progress: 0.34,
            ),
            const SizedBox(height: PaperSpace.s30),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(
                    'On your shelf',
                    style: PaperText.sectionTitle.copyWith(color: c.ink),
                  ),
                ),
                Text(
                  'Recent',
                  style: PaperText.label.copyWith(color: c.textTertiary),
                ),
                Icon(Icons.arrow_drop_down, size: 18, color: c.textTertiary),
              ],
            ),
            const SizedBox(height: PaperSpace.s16),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 0 : 12),
              child: GridView.count(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisCount: compact
                    ? PaperLayout.shelfColumnsPhone
                    : PaperLayout.shelfColumnsTablet,
                crossAxisSpacing: PaperSpace.s24,
                mainAxisSpacing: PaperSpace.s18,
                childAspectRatio: 2 / 3.25,
                children: [
                  for (final (title, author, pct) in _shelf)
                    Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: BookCover(title: title, author: author),
                          ),
                        ),
                        const SizedBox(height: PaperSpace.s8),
                        PaperProgressBar(
                          value: pct,
                          height: 3,
                          trackColor: c.line,
                          fillColor: c.progressSoft,
                        ),
                      ],
                    ),
                ],
              ),
            ),

            const SizedBox(height: 48),
            const Eyebrow('Book detail'),
            const SizedBox(height: PaperSpace.s16),
            // Phone layout is not designed yet (plan S5.7.1); stacking the hero is a placeholder.
            Flex(
              direction: compact ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BookCover(
                  title: 'Middlemarch',
                  author: 'George Eliot',
                  size: CoverSize.hero,
                  width: compact ? 150 : null,
                ),
                const SizedBox(width: PaperSpace.s30, height: PaperSpace.s24),
                _expandIf(
                  !compact,
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        softHyphenate('Middlemarch'),
                        style: PaperText.detailTitle.copyWith(color: c.ink),
                      ),
                      const SizedBox(height: PaperSpace.s10),
                      Text(
                        'A Study of Provincial Life',
                        style: PaperText.subtitle.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                      const SizedBox(height: PaperSpace.s10),
                      Text(
                        'George Eliot · 1871',
                        style: PaperText.meta.copyWith(color: c.textSecondary),
                      ),
                      const SizedBox(height: PaperSpace.s18),
                      Wrap(
                        spacing: PaperSpace.s18,
                        runSpacing: PaperSpace.s8,
                        children: [
                          for (final (v, l) in const [
                            ('880', 'pages'),
                            ('14h 20m', 'left'),
                            ('12', 'highlights'),
                          ])
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  v,
                                  style: PaperText.statValue.copyWith(
                                    color: c.ink,
                                  ),
                                ),
                                Text(
                                  l,
                                  style: PaperText.caption.copyWith(
                                    color: c.textTertiary,
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                      const SizedBox(height: PaperSpace.s16),
                      Wrap(
                        spacing: PaperSpace.s10,
                        runSpacing: PaperSpace.s10,
                        children: [
                          PillButton.primary(
                            label: 'Continue · 34%',
                            onPressed: () {},
                          ),
                          PillButton.secondary(
                            label: 'Notes',
                            onPressed: () {},
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: PaperSpace.s34),
            Text(
              'Dorothea Brooke, earnest and idealistic, marries the dry scholar Casaubon and discovers '
              'how little her hopes fit the life she has chosen. Around her, the town of Middlemarch '
              "turns: a young doctor's ambition, a banker's buried past, and the slow work of ordinary lives.",
              style: PaperText.description.copyWith(color: c.textBody),
            ),
            const SizedBox(height: PaperSpace.s30),
            const Eyebrow('Contents'),
            for (final (title, status) in _contents)
              PaperListRow(title: title, trailing: status, onTap: () {}),

            const SizedBox(height: 48),
            const Eyebrow('Reading view'),
            const SizedBox(height: PaperSpace.s16),
            const _ReadingSample(),

            const SizedBox(height: 48),
            const Eyebrow('Theme'),
            const SizedBox(height: PaperSpace.s12),
            ValueListenableBuilder(
              valueListenable: widget.themeMode,
              builder: (context, mode, _) => SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, label: Text('System')),
                  ButtonSegment(value: ThemeMode.light, label: Text('Paper')),
                  ButtonSegment(value: ThemeMode.dark, label: Text('Night')),
                ],
                selected: {mode},
                onSelectionChanged: (s) => widget.themeMode.value = s.first,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Static recreation of the reading column (drop cap, highlight, footer scrubber).
/// The real reader renders through Readium; this is for type/colour QA only.
class _ReadingSample extends StatelessWidget {
  const _ReadingSample();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final body = PaperText.readingBody.copyWith(color: c.ink);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Eyebrow('Chapter XI', color: c.accent, chapter: true),
        const SizedBox(height: PaperSpace.s10),
        Text.rich(
          TextSpan(
            style: body,
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.top,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6, right: 8),
                  child: Text(
                    'L',
                    style: PaperText.dropCap.copyWith(color: c.dropCap),
                  ),
                ),
              ),
              const TextSpan(
                text:
                    'ydgate, in fact, was already conscious of being fascinated by a woman strikingly '
                    'different from Miss Brooke. ',
              ),
              TextSpan(
                text: 'Certainly nature had never meant him for a hero of melodrama.',
                style: TextStyle(backgroundColor: c.highlight),
              ),
            ],
          ),
          textAlign: TextAlign.justify,
        ),
        const SizedBox(height: PaperSpace.s24),
        PaperProgressBar(
          value: 301 / 880,
          height: 3,
          trackColor: c.line,
          fillColor: c.progressSoft,
        ),
        const SizedBox(height: PaperSpace.s10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Page 301 of 880',
              style: PaperText.small.copyWith(color: c.textFaint),
            ),
            Text(
              '18 min left in chapter',
              style: PaperText.small.copyWith(color: c.textFaint),
            ),
          ],
        ),
      ],
    );
  }
}

Widget _expandIf(bool expand, Widget child) =>
    expand ? Expanded(child: child) : child;
