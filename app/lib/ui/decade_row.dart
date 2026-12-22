import 'package:material_ui/material_ui.dart';

import '../data/decades.dart';
import '../theme/paper_theme.dart';

/// Browse comics by decade, as on the web (backlog B9.2): the decades with their
/// counts, then, in one, In order (as published) or By series and its years.
class DecadeRow extends StatelessWidget {
  const DecadeRow({
    super.key,
    required this.decades,
    required this.choice,
    required this.onChoose,
    this.bySeries,
    this.onBySeries,
  });

  final Decades decades;
  final DecadeChoice choice;
  final ValueChanged<DecadeChoice> onChoose;

  /// Null in a search, whose results are a list.
  final bool? bySeries;
  final ValueChanged<bool>? onBySeries;

  /// 9,012, as the web writes it.
  static String count(int n) =>
      '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

  static String _comics(int n) => '${count(n)} ${n == 1 ? 'comic' : 'comics'}';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget chip(
      String label,
      bool selected,
      VoidCallback choose, {
      int? count,
    }) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: ChoiceChip(
        showCheckmark: false,
        label: Text.rich(
          TextSpan(
            text: label,
            children: [
              if (count != null)
                TextSpan(
                  text: '  ${DecadeRow.count(count)}',
                  style: selected ? null : TextStyle(color: c.textSecondary),
                ),
            ],
          ),
          semanticsLabel: count == null ? null : '$label, ${_comics(count)}',
        ),
        selected: selected,
        onSelected: (_) => choose(),
      ),
    );
    Widget row(List<Widget> chips) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: chips),
    );
    final first = int.tryParse(choice.decade);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row([
          chip('All', choice.decade.isEmpty, () => onChoose(everyDecade)),
          for (final (decade, count) in decades.counts)
            chip(
              '${decade}s',
              choice.decade == '$decade',
              () => onChoose((decade: '$decade', year: null)),
              count: count,
            ),
          if (decades.undated > 0)
            chip(
              'Undated',
              choice.decade == 'undated',
              () => onChoose((decade: 'undated', year: null)),
              count: decades.undated,
            ),
        ]),
        if (first != null)
          row([
            if (bySeries case final bool grouped) ...[
              chip('In order', !grouped, () => onBySeries?.call(false)),
              chip('By series', grouped, () => onBySeries?.call(true)),
              const SizedBox(width: 12),
            ],
            chip(
              'All years',
              choice.year == null,
              () => onChoose((decade: choice.decade, year: null)),
            ),
            for (var year = first; year < first + 10; year++)
              chip(
                '$year',
                choice.year == year,
                () => onChoose((decade: choice.decade, year: year)),
              ),
          ]),
      ],
    );
  }
}
