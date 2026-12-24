// Page colours of the reader's own and the page theme by time of day (backlog
// B3.8), in their own window opened from the reading settings, so the
// settings stay short. Both sync with the other settings.
import 'package:material_ui/material_ui.dart';

import '../data/page_schedule.dart';
import '../data/reading_defaults.g.dart';
import '../data/reading_settings.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';

/// Page and text colours as hue, saturation and lightness, with the contrast
/// between them and a warning when the text is hard to read.
class CustomColours extends StatefulWidget {
  const CustomColours({
    super.key,
    required this.colors,
    required this.onChanged,
  });

  final PageColors colors;
  final ValueChanged<PageColors> onChanged;

  @override
  State<CustomColours> createState() => _CustomColoursState();
}

class _CustomColoursState extends State<CustomColours> {
  bool _text = false;
  final _hex = TextEditingController();

  Color get _color => _text ? widget.colors.ink : widget.colors.bg;

  void _change(Color color) => widget.onChanged(
    _text
        ? widget.colors.copyWith(ink: color)
        : widget.colors.copyWith(bg: color),
  );

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final own = widget.colors;
    final hsl = HSLColor.fromColor(_color);
    final hex = hexOf(_color);
    if (_hex.text.toUpperCase() != hex && !_hexFocus.hasFocus) _hex.text = hex;
    Widget slider(
      String label,
      double value,
      double max,
      HSLColor Function(double) set,
    ) => Row(
      children: [
        SizedBox(
          width: 88,
          child: Text(label, style: PaperText.body.copyWith(color: c.ink)),
        ),
        Expanded(
          child: Slider(
            key: ValueKey('custom-${label.toLowerCase()}'),
            max: max,
            value: value.clamp(0, max),
            semanticFormatterCallback: (v) => max == 360
                ? '$label ${v.round()} degrees'
                : '$label ${(v * 100).round()}%',
            onChanged: (v) => _change(set(v).toColor()),
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Custom colours',
          style: PaperText.label.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: PaperSpace.s8),
        Row(
          children: [
            Container(
              width: 58,
              height: 58,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: own.bg,
                borderRadius: BorderRadius.circular(PaperRadius.swatch),
                border: Border.all(color: c.line),
              ),
              child: ExcludeSemantics(
                child: Text(
                  'Aa',
                  style: PaperText.listItem.copyWith(
                    fontSize: 20,
                    color: own.ink,
                  ),
                ),
              ),
            ),
            const SizedBox(width: PaperSpace.s16),
            for (final (text, label) in [(false, 'Page'), (true, 'Text')]) ...[
              ChoiceChip(
                key: ValueKey('custom-target-${label.toLowerCase()}'),
                label: Text(label),
                selected: _text == text,
                onSelected: (_) => setState(() => _text = text),
              ),
              const SizedBox(width: PaperSpace.s8),
            ],
          ],
        ),
        slider('Hue', hsl.hue, 360, hsl.withHue),
        slider('Saturation', hsl.saturation, 1, hsl.withSaturation),
        slider('Lightness', hsl.lightness, 1, hsl.withLightness),
        TextField(
          key: const ValueKey('custom-hex'),
          controller: _hex,
          focusNode: _hexFocus,
          decoration: InputDecoration(
            labelText: '${_text ? 'Text' : 'Page'} colour',
            hintText: '#RRGGBB',
          ),
          onChanged: (value) {
            final color = colorOf(value.startsWith('#') ? value : '#$value');
            if (color != null) _change(color);
          },
        ),
        const SizedBox(height: PaperSpace.s8),
        Semantics(
          liveRegion: true,
          child: Text(
            own.low
                ? 'Contrast ${own.contrast.toStringAsFixed(1)}:1: text may be '
                      'hard to read. ${ReadingDefaults.minContrast.toStringAsFixed(1)}:1 '
                      'or more is easier.'
                : 'Contrast ${own.contrast.toStringAsFixed(1)}:1.',
            key: const ValueKey('contrast-note'),
            style: (own.low ? PaperText.status : PaperText.caption).copyWith(
              color: own.low ? c.ink : c.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  final _hexFocus = FocusNode();
}

/// Switches the page colour and warmth between a day and a night look, at
/// set times or at sunrise and sunset for a place picked from the list or
/// typed in. The device's location is never asked for.
class ThemeScheduleControls extends StatefulWidget {
  const ThemeScheduleControls({
    super.key,
    required this.schedule,
    required this.onChanged,
    required this.now,
  });

  final ThemeSchedule? schedule;
  final ValueChanged<ThemeSchedule?> onChanged;

  /// The time, for "Night now · day from 07:00".
  final DateTime now;

  @override
  State<ThemeScheduleControls> createState() => _ThemeScheduleControlsState();
}

const _other = '';

class _ThemeScheduleControlsState extends State<ThemeScheduleControls> {
  late bool _typing = _unlisted(widget.schedule?.place);
  late final _lat = TextEditingController(
    text: widget.schedule?.place?.lat.toString() ?? '',
  );
  late final _lon = TextEditingController(
    text: widget.schedule?.place?.lon.toString() ?? '',
  );

  static bool _unlisted(Place? place) =>
      place != null && !ReadingDefaults.places.any((p) => p.name == place.name);

  @override
  void dispose() {
    _lat.dispose();
    _lon.dispose();
    super.dispose();
  }

  void _typed() {
    final lat = double.tryParse(_lat.text.trim());
    final lon = double.tryParse(_lon.text.trim());
    final schedule = widget.schedule;
    if (schedule == null || lat == null || lon == null) return;
    if (lat.abs() > 90 || lon.abs() > 180) return;
    widget.onChanged(
      schedule.copyWith(
        place: (
          name: '${lat.toStringAsFixed(2)}, ${lon.toStringAsFixed(2)}',
          lat: lat,
          lon: lon,
        ),
      ),
    );
  }

  Future<void> _pickTime(bool day) async {
    final schedule = widget.schedule!;
    final [h, m] = (day ? schedule.dayAt : schedule.nightAt)
        .split(':')
        .map(int.parse)
        .toList();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: h, minute: m),
      helpText: day ? 'Day from' : 'Night from',
    );
    if (picked == null || !mounted) return;
    final clock =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    widget.onChanged(
      day ? schedule.copyWith(dayAt: clock) : schedule.copyWith(nightAt: clock),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final schedule = widget.schedule;
    final body = PaperText.body.copyWith(color: c.ink);
    final caption = PaperText.caption.copyWith(color: c.textSecondary);
    final local = MaterialLocalizations.of(context);
    String clock(String hhmm) {
      final [h, m] = hhmm.split(':').map(int.parse).toList();
      return local.formatTimeOfDay(
        TimeOfDay(hour: h, minute: m),
        alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
      );
    }

    Widget look(
      String label,
      ScheduledLook value,
      ValueChanged<ScheduledLook> change,
    ) {
      final key = label.toLowerCase();
      return Row(
        children: [
          SizedBox(width: 64, child: Text(label, style: body)),
          DropdownButton<PageTheme>(
            key: ValueKey('schedule-$key'),
            value: value.pageTheme,
            underline: const SizedBox.shrink(),
            items: [
              for (final t in PageTheme.values)
                if (t != PageTheme.auto)
                  DropdownMenuItem(value: t, child: Text(t.label)),
            ],
            onChanged: (t) {
              if (t != null) change((pageTheme: t, warmth: value.warmth));
            },
          ),
          Expanded(
            child: Slider(
              key: ValueKey('schedule-$key-warmth'),
              value: value.warmth,
              semanticFormatterCallback: (v) => v == 0
                  ? '$label warmth off'
                  : '$label warmth ${(6500 - v * 4300).round()} Kelvin',
              onChanged: (v) => change((pageTheme: value.pageTheme, warmth: v)),
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const ValueKey('schedule'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text('Change by time of day', style: body),
          value: schedule != null,
          onChanged: (on) =>
              widget.onChanged(on ? ThemeSchedule.start() : null),
        ),
        if (schedule != null) ...[
          Wrap(
            spacing: PaperSpace.s8,
            children: [
              for (final mode in ScheduleMode.values)
                ChoiceChip(
                  key: ValueKey('schedule-${mode.name}'),
                  label: Text(mode.label),
                  selected: schedule.mode == mode,
                  onSelected: (_) => widget.onChanged(
                    schedule.copyWith(
                      mode: mode,
                      place:
                          schedule.place ??
                          (mode == ScheduleMode.sunset
                              ? ReadingDefaults.places.firstWhere(
                                  (p) => p.name == 'London',
                                )
                              : null),
                    ),
                  ),
                ),
            ],
          ),
          if (schedule.mode == ScheduleMode.times)
            for (final day in [true, false])
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(day ? 'Day from' : 'Night from', style: body),
                trailing: TextButton(
                  key: ValueKey(day ? 'day-at' : 'night-at'),
                  onPressed: () => _pickTime(day),
                  child: Text(clock(day ? schedule.dayAt : schedule.nightAt)),
                ),
              )
          else ...[
            Row(
              children: [
                SizedBox(width: 64, child: Text('Place', style: body)),
                Expanded(
                  child: DropdownButton<String>(
                    key: const ValueKey('place'),
                    isExpanded: true,
                    value: _typing ? _other : schedule.place?.name,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final p in ReadingDefaults.places)
                        DropdownMenuItem(value: p.name, child: Text(p.name)),
                      const DropdownMenuItem(
                        value: _other,
                        child: Text('Somewhere else…'),
                      ),
                    ],
                    onChanged: (name) {
                      if (name == _other) {
                        setState(() => _typing = true);
                        return;
                      }
                      setState(() => _typing = false);
                      final place = ReadingDefaults.places
                          .where((p) => p.name == name)
                          .firstOrNull;
                      if (place != null) {
                        widget.onChanged(schedule.copyWith(place: place));
                      }
                    },
                  ),
                ),
              ],
            ),
            if (_typing)
              Row(
                children: [
                  for (final (controller, label) in [
                    (_lat, 'Latitude'),
                    (_lon, 'Longitude'),
                  ]) ...[
                    Expanded(
                      child: TextField(
                        key: ValueKey(label.toLowerCase()),
                        controller: controller,
                        keyboardType: const TextInputType.numberWithOptions(
                          signed: true,
                          decimal: true,
                        ),
                        decoration: InputDecoration(labelText: label),
                        onChanged: (_) => _typed(),
                      ),
                    ),
                    if (label == 'Latitude')
                      const SizedBox(width: PaperSpace.s16),
                  ],
                ],
              ),
            Text(
              'Sunrise and sunset are worked out for this place. Your '
              'location is never used.',
              style: caption,
            ),
          ],
          look(
            'Day',
            schedule.day,
            (v) => widget.onChanged(schedule.copyWith(day: v)),
          ),
          look(
            'Night',
            schedule.night,
            (v) => widget.onChanged(schedule.copyWith(night: v)),
          ),
          Builder(
            builder: (context) {
              final night = schedule.isNight(widget.now);
              final next = schedule.nextChange(widget.now)?.toLocal();
              final at = next == null
                  ? ''
                  : ' · ${night ? 'day' : 'night'} from ${local.formatTimeOfDay(TimeOfDay.fromDateTime(next), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))}';
              return Semantics(
                liveRegion: true,
                child: Text(
                  '${night ? 'Night' : 'Day'} now$at',
                  key: const ValueKey('schedule-now'),
                  style: caption,
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

/// The Page colours window: custom colours and the schedule. It recolours
/// with the page as they change. Editing the colours picks Custom, unless a
/// schedule is choosing the colours.
Future<void> showPageColours(
  BuildContext context, {
  required Session session,
  required bool appNight,
}) => showDialog<void>(
  context: context,
  barrierColor: Colors.black26,
  builder: (context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final s = session.readingHere;
      // A book's own colours come before the schedule's (B3.6).
      final scheduled = s.themeSchedule != null && session.ownReading == null;
      void set(ReadingSettings value) => session.setReadingHere(value);
      return Theme(
        data: session.readingNow.theme(
          night: appNight,
          highContrast: MediaQuery.highContrastOf(context),
          accent: session.accent,
        ),
        child: Builder(
          builder: (context) {
            final c = context.colors;
            return Dialog(
              key: const ValueKey('page-colours-window'),
              backgroundColor: c.sheet,
              insetPadding: const EdgeInsets.all(PaperSpace.s16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(PaperSpace.s22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                'Page colours',
                                style: PaperText.sheetTitle.copyWith(
                                  color: c.ink,
                                ),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('Done'),
                          ),
                        ],
                      ),
                      const SizedBox(height: PaperSpace.s16),
                      CustomColours(
                        colors: s.pageColors,
                        onChanged: (colors) => set(
                          scheduled
                              ? s.copyWith(pageColors: colors)
                              : s.copyWith(
                                  pageColors: colors,
                                  pageTheme: PageTheme.custom,
                                ),
                        ),
                      ),
                      const SizedBox(height: PaperSpace.s16),
                      ThemeScheduleControls(
                        schedule: s.themeSchedule,
                        now: session.clock(),
                        onChanged: (schedule) => set(s.withSchedule(schedule)),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  ),
);
