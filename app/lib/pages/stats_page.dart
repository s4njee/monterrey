// The reader's own reading in numbers (backlog B10.9): nobody else sees it.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/models.dart';
import '../data/personal.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/decade_row.dart';
import '../ui/paper_widgets.dart';
import 'book_page.dart';
import 'browse_page.dart';
import 'choose_books.dart';
import 'common.dart';
import 'lists_page.dart';

/// The device's time zone by its name (Europe/Paris), which decides the day a
/// book was finished on; UTC when the system doesn't say.
Future<String> timeZone() async {
  try {
    return await const MethodChannel('dev.monterrey/device')
            .invokeMethod<String>('timeZone') ??
        'UTC';
  } catch (_) {
    return 'UTC';
  }
}

class StatsPage extends StatefulWidget {
  const StatsPage({super.key, required this.session});
  final Session session;

  @override
  State<StatsPage> createState() => _StatsPageState();
}

class _StatsPageState extends State<StatsPage> {
  late final int _thisYear = session.clock().year;
  late int _year = _thisYear;
  ReadingStats? _stats;
  int _goal = 0;
  String? _error;
  int _request = 0;

  /// The month shown under the bars.
  int? _month;

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      // What was read here counts first.
      await session.syncNow();
      final api = session.api!;
      final (stats, goals) = await (
        api.stats(_year, await timeZone()),
        api.items('goal'),
      ).wait;
      if (!mounted || request != _request) return;
      final goal = goals.where((item) => item['id'] == '$_year').firstOrNull;
      setState(() {
        _stats = stats;
        _goal = (goal?['value'] as Json?)?['books'] as int? ?? 0;
        _error = null;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(
        () => _error = errorMessage(
          error is ParallelWaitError ? _first(error) : error,
          'Could not load your statistics.',
        ),
      );
    }
  }

  static Object _first(ParallelWaitError<dynamic, dynamic> error) {
    final (stats, goals) = error.errors as (AsyncError?, AsyncError?);
    return (stats ?? goals)!.error;
  }

  void _show(int year) {
    setState(() {
      _year = year;
      _month = null;
      _stats = null;
    });
    unawaited(_load());
  }

  Future<void> _setGoal() async {
    final text = await askText(
      context,
      'Books in $_year',
      'Your goal, or 0 for none',
      initial: _goal > 0 ? '$_goal' : '',
      maxLength: 5,
    );
    final books = int.tryParse(text ?? '');
    if (books == null || books < 0 || books > 10000 || !mounted) return;
    try {
      await session.api!.putItem(
        'goal',
        '$_year',
        books == 0 ? null : {'books': books},
      );
      if (mounted) setState(() => _goal = books);
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not save the goal.'));
      }
    }
  }

  Future<void> _export(BuildContext button, String what) async {
    final box = button.findRenderObject() as RenderBox?;
    final origin = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    try {
      final bytes = await session.api!.statsExport(what, await timeZone());
      final folder = await getTemporaryDirectory();
      final file = File('${folder.path}/reading-$what.csv');
      await file.writeAsBytes(bytes);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/csv')],
          sharePositionOrigin: origin,
        ),
      );
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not export your reading.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final stats = _stats;
    final gutter = pageGutter(context);
    final years = {
      _thisYear,
      _year,
      for (final year in stats?.years ?? const <Json>[]) year['year'] as int,
    }.toList()..sort((a, b) => b - a);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your reading'),
        actions: [
          DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              value: _year,
              onChanged: (year) => year == null ? null : _show(year),
              items: [
                for (final year in years)
                  DropdownMenuItem(value: year, child: Text('$year')),
              ],
            ),
          ),
          SizedBox(width: gutter),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 28),
          children: [
            if (_error != null)
              InlineError(message: _error!, onRetry: _load)
            else if (stats == null)
              const LinearProgressIndicator()
            else
              ..._sections(stats),
          ],
        ),
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 10),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleLarge),
    ),
  );

  Widget _line(String title, String detail, {VoidCallback? onTap}) =>
      PaperListRow(title: title, trailing: detail, onTap: onTap);

  List<Widget> _sections(ReadingStats stats) {
    final c = context.colors;
    return [
      Wrap(
        spacing: 28,
        runSpacing: 16,
        children: [
          for (final (value, label) in [
            (
              '${stats.finished}',
              stats.finished == 1 ? 'book finished' : 'books finished',
            ),
            (readingTime(stats.seconds), 'read'),
            (DecadeRow.count(stats.pages), 'pages'),
            (
              '${stats.currentStreak}',
              stats.currentStreak == 1 ? 'day in a row' : 'days in a row',
            ),
            ('${stats.longestStreak}', 'longest run of days'),
          ])
            MergeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value,
                    style: PaperText.cardTitle.copyWith(color: c.ink),
                  ),
                  Text(
                    label,
                    style: PaperText.caption.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
        ],
      ),
      if (_goal > 0) ...[
        _heading(
          stats.finished >= _goal ? 'You reached your goal' : 'Your goal',
        ),
        Text('${stats.finished} of $_goal books in $_year'),
        const SizedBox(height: 8),
        PaperProgressBar(value: (stats.finished / _goal).clamp(0, 1)),
      ],
      if (_goal > 0 || _year == _thisYear)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: _setGoal,
            child: Text(_goal > 0 ? 'Change goal…' : 'Set a goal for $_year…'),
          ),
        ),
      _heading('Time read in $_year'),
      if (stats.days.isEmpty)
        Text('Time is counted as you turn pages. Nothing yet for $_year.')
      else
        MonthBars(
          months: stats.months,
          chosen: _month,
          onChoose: (month) =>
              setState(() => _month = _month == month ? null : month),
        ),
      if (stats.years.length > 1) ...[
        _heading('Year by year'),
        for (final year in stats.years)
          _line(
            '${year['year']}',
            [
              bookCount(year['finished'] as int? ?? 0),
              readingTime(year['seconds'] as int? ?? 0),
              '${DecadeRow.count(year['pages'] as int? ?? 0)} pages',
            ].join(' · '),
            onTap: () => _show(year['year'] as int),
          ),
      ],
      if (stats.authors.isNotEmpty) ...[
        _heading('Authors you read most'),
        for (final author in stats.authors)
          _line(
            author['name'] as String,
            [
              bookCount(author['books'] as int? ?? 0),
              if ((author['seconds'] as int? ?? 0) > 0)
                readingTime(author['seconds'] as int),
            ].join(' · '),
            onTap: () =>
                openTerm(context, session, 'person', author['name'] as String),
          ),
      ],
      if (stats.books.isNotEmpty) ...[
        _heading('Finished in $_year'),
        for (final book in stats.books)
          _line(
            book['title'] as String,
            dayText(
              DateTime.fromMillisecondsSinceEpoch(book['finishedAt'] as int),
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BookPage(
                  session: session,
                  summary: Book({
                    'id': book['bookId'],
                    'title': book['title'],
                    'authors': book['authors'],
                    'format': '',
                  }),
                ),
              ),
            ),
          ),
      ],
      _heading('Keep a copy'),
      Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          for (final (what, label) in const [
            ('days', 'Each day (CSV)'),
            ('finished', 'Books finished (CSV)'),
          ])
            Builder(
              builder: (button) => PillButton.secondary(
                label: label,
                onPressed: () => _export(button, what),
              ),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Text(
        'Nobody else can see this page. An admin sees only totals for the '
        'whole server.',
        style: PaperText.caption.copyWith(color: c.textSecondary),
      ),
    ];
  }
}

/// Time read each month: one measure, so one colour and no legend. A tap on a
/// month says its time and pages.
class MonthBars extends StatelessWidget {
  const MonthBars({
    super.key,
    required this.months,
    required this.chosen,
    required this.onChoose,
  });

  final List<({int seconds, int pages})> months;
  final int? chosen;
  final ValueChanged<int> onChoose;

  String _text(int month) =>
      '${monthNames[month]}: ${readingTime(months[month].seconds)}, '
      '${DecadeRow.count(months[month].pages)} pages';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const height = 140.0;
    final most = months.fold(1, (n, m) => m.seconds > n ? m.seconds : n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final (i, month) in months.indexed)
              Expanded(
                child: Semantics(
                  label: _text(i),
                  button: true,
                  selected: chosen == i,
                  excludeSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChoose(i),
                    child: Column(
                      children: [
                        Container(
                          height: height,
                          alignment: Alignment.bottomCenter,
                          decoration: BoxDecoration(
                            border: Border(bottom: BorderSide(color: c.line)),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 28),
                            height: month.seconds == 0
                                ? 0
                                : (month.seconds / most * (height - 4)).clamp(
                                    3,
                                    height,
                                  ),
                            decoration: BoxDecoration(
                              color: chosen == null || chosen == i
                                  ? c.accent
                                  : c.accent.withValues(alpha: 0.45),
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(4),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          monthNames[i][0],
                          style: PaperText.small.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          chosen == null
              ? 'Tap a month for its time and pages.'
              : _text(chosen!),
          style: PaperText.caption.copyWith(color: c.textSecondary),
        ),
      ],
    );
  }
}
