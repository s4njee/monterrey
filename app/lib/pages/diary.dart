// The reader's own rating, review and the times they read a book (backlog
// B10.8). Nobody else sees them; they sync, and work offline.
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/personal.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'choose_books.dart';

class BookDiary extends StatelessWidget {
  const BookDiary({super.key, required this.session, required this.book});

  final Session session;
  final Book book;

  Future<void> _write(BuildContext context, Review review) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _ReviewDialog(text: review.text),
    );
    if (text == null) return;
    await session.saveReview(book, (rating: review.rating, text: text));
  }

  Future<void> _dates(BuildContext context, [Reading? reading]) async {
    final changed = await showDialog<Reading>(
      context: context,
      builder: (_) =>
          ReadingDatesDialog(reading: reading ?? Reading(newReadingMarkId())),
    );
    if (changed != null) await session.saveReading(book, changed);
  }

  Future<void> _remove(BuildContext context, Reading reading) async {
    if (await confirm(
      context,
      'Remove this reading?',
      '${reading.text} is taken out of your diary and your statistics.',
      'Remove',
    )) {
      await session.deleteReading(book, reading);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session.syncUpdates,
    builder: (context, _) {
      final c = context.colors;
      final review = session.review(book.id);
      final readings = session.readings(book.id);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Your diary'),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var star = 1; star <= 5; star++)
                Semantics(
                  selected: review.rating == star,
                  child: IconButton(
                    // The same star again takes the rating off.
                    tooltip: review.rating == star
                        ? 'Take off your rating'
                        : star == 1
                        ? 'Rate 1 star'
                        : 'Rate $star stars',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      star <= review.rating ? Icons.star : Icons.star_border,
                      color: star <= review.rating ? c.accent : c.textSecondary,
                    ),
                    onPressed: () => session.saveReview(book, (
                      rating: review.rating == star ? 0 : star,
                      text: review.text,
                    )),
                  ),
                ),
            ],
          ),
          if (review.text.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(review.text, style: Theme.of(context).textTheme.bodyLarge),
          ],
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                onPressed: () => _write(context, review),
                child: Text(
                  review.text.isEmpty ? 'Write a review…' : 'Edit review…',
                ),
              ),
              TextButton(
                onPressed: () => _dates(context),
                child: const Text('Add a time you read it…'),
              ),
            ],
          ),
          for (final reading in readings)
            Row(
              children: [
                Expanded(
                  child: Text(
                    reading.text,
                    style: PaperText.body.copyWith(color: c.ink),
                  ),
                ),
                IconButton(
                  tooltip: 'Change dates: ${reading.text}',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () => _dates(context, reading),
                ),
                IconButton(
                  tooltip: 'Remove: ${reading.text}',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: () => _remove(context, reading),
                ),
              ],
            ),
        ],
      );
    },
  );
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({required this.text});
  final String text;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  late final _text = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Your review'),
    content: SizedBox(
      width: 480,
      child: TextField(
        controller: _text,
        autofocus: true,
        minLines: 4,
        maxLines: 10,
        maxLength: 12000,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(helperText: 'Only you can see it.'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: const Text('Save'),
      ),
    ],
  );
}

/// The days a reading began and ended. A day that isn't changed keeps its time.
class ReadingDatesDialog extends StatefulWidget {
  const ReadingDatesDialog({super.key, required this.reading});
  final Reading reading;

  @override
  State<ReadingDatesDialog> createState() => _ReadingDatesDialogState();
}

class _ReadingDatesDialogState extends State<ReadingDatesDialog> {
  late int? _start = widget.reading.startedAt;
  late int? _end = widget.reading.endedAt;
  late bool _stopped = widget.reading.stoppedAt != null;

  bool get _backwards =>
      _start != null &&
      _end != null &&
      DateUtils.dateOnly(_date(_end!))
          .isBefore(DateUtils.dateOnly(_date(_start!)));

  static DateTime _date(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

  Future<void> _pick(int? was, ValueChanged<int> pick) async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: was == null ? now : _date(was),
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (day == null || !mounted) return;
    if (was != null && DateUtils.isSameDay(day, _date(was))) return;
    // The middle of the day, but never later than now.
    final noon = DateTime(day.year, day.month, day.day, 12);
    setState(
      () => pick((noon.isAfter(now) ? now : noon).millisecondsSinceEpoch),
    );
  }

  Widget _row(String label, int? value, ValueChanged<int?> change) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: Text(value == null ? 'Not set' : dayText(_date(value))),
    onTap: () => _pick(value, change),
    trailing: value == null
        ? const Icon(Icons.calendar_today_outlined)
        : IconButton(
            tooltip: 'Clear',
            icon: const Icon(Icons.clear),
            onPressed: () => setState(() => change(null)),
          ),
  );

  void _save() {
    final start = _start;
    var end = _end;
    if (start != null && end != null && end < start) end = start;
    Navigator.pop(
      context,
      Reading(
        widget.reading.id,
        startedAt: start,
        finishedAt: _stopped ? null : end,
        stoppedAt: _stopped ? end : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('When you read it'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _row('Started', _start, (value) => _start = value),
          _row('Ended', _end, (value) => _end = value),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Stopped before the end'),
            value: _stopped && _end != null,
            onChanged: _end == null
                ? null
                : (value) => setState(() => _stopped = value!),
          ),
          if (_backwards) const Text('It ends before it begins.'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: _backwards || (_start == null && _end == null)
            ? null
            : _save,
        child: const Text('Save'),
      ),
    ],
  );
}
