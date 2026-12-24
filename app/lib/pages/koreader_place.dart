// Where KOReader was in a book (backlog B12.2), to open there if the reader
// chooses to. Nothing moves by itself: an e-reader that was left behind would
// undo what was read since.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../theme/paper_theme.dart';

/// "43% on Kobo, 23 Dec, 18:04".
String koreaderText(Json place, MaterialLocalizations words) {
  final at = DateTime.fromMillisecondsSinceEpoch(place['updatedAt'] as int);
  final device = place['device'] as String? ?? '';
  return '${((place['percentage'] as num) * 100).round()}% on '
      '${device.isEmpty ? 'KOReader' : device}, '
      '${words.formatShortDate(at)}, '
      '${words.formatTimeOfDay(TimeOfDay.fromDateTime(at))}';
}

class KoreaderPlace extends StatefulWidget {
  const KoreaderPlace({
    super.key,
    required this.api,
    required this.book,
    required this.onOpen,
  });

  final MonterreyApi api;
  final Book book;

  /// Opens the book at a Locator.
  final ValueChanged<Json> onOpen;

  @override
  State<KoreaderPlace> createState() => _KoreaderPlaceState();
}

class _KoreaderPlaceState extends State<KoreaderPlace> {
  Json? _place;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(KoreaderPlace old) {
    super.didUpdateWidget(old);
    if (old.book.id != widget.book.id) {
      _place = null;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final id = widget.book.id;
    try {
      final place = await widget.api.koreaderPlace(id);
      if (mounted && id == widget.book.id) setState(() => _place = place);
    } on AppError {
      // Offline, or an older server: there's nothing to offer.
    }
  }

  @override
  Widget build(BuildContext context) {
    final place = _place;
    if (place == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(
            'KOReader: ${koreaderText(place, MaterialLocalizations.of(context))}',
            style: PaperText.meta.copyWith(color: context.colors.textSecondary),
          ),
          TextButton(
            onPressed: () => widget.onOpen(place['locator'] as Json),
            child: const Text('Use this place'),
          ),
        ],
      ),
    );
  }
}
