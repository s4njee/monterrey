// Page colours of the reader's own and the page theme by time of day (backlog
// B3.8): a day look and a night look, switched at set local times or at
// sunrise and sunset for a place the reader picked. Never the device's
// location. Mirrors web/src/reader/pageSchedule.ts; both are checked against
// design/reading-settings.json's sunCases.
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import 'reading_defaults.g.dart';
import 'reading_settings.dart';

/// A colour as #RRGGBB.
String hexOf(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// A #RRGGBB colour, or null.
Color? colorOf(Object? raw) {
  if (raw is! String || !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(raw)) {
    return null;
  }
  return Color(0xFF000000 | int.parse(raw.substring(1), radix: 16));
}

/// WCAG relative luminance.
double luminanceOf(Color color) {
  double channel(double c) =>
      c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

/// WCAG contrast ratio, 1 … 21.
double contrastOf(Color a, Color b) {
  final x = luminanceOf(a), y = luminanceOf(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// The reader's own page and text colours.
@immutable
class PageColors {
  const PageColors(this.bg, this.ink);

  final Color bg;
  final Color ink;

  static final fallback = PageColors(
    colorOf(ReadingDefaults.customBg)!,
    colorOf(ReadingDefaults.customInk)!,
  );

  /// What an e-ink screen shows best (B12.7).
  static const eInk = PageColors(Color(0xFFFFFFFF), Color(0xFF000000));

  double get contrast => contrastOf(bg, ink);

  /// Whether the text is hard to read: below WCAG AA for body text.
  bool get low => contrast < ReadingDefaults.minContrast;

  /// Whether the page is darker than its text.
  bool get isDark => luminanceOf(bg) < luminanceOf(ink);

  Map<String, Object> toJson() => {'bg': hexOf(bg), 'ink': hexOf(ink)};

  static PageColors? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final bg = colorOf(raw['bg']), ink = colorOf(raw['ink']);
    return bg == null || ink == null ? null : PageColors(bg, ink);
  }

  PageColors copyWith({Color? bg, Color? ink}) =>
      PageColors(bg ?? this.bg, ink ?? this.ink);

  @override
  bool operator ==(Object other) =>
      other is PageColors &&
      hexOf(bg) == hexOf(other.bg) &&
      hexOf(ink) == hexOf(other.ink);

  @override
  int get hashCode => Object.hash(hexOf(bg), hexOf(ink));
}

/// Where sunrise and sunset are worked out for.
typedef Place = ({String name, double lat, double lon});

/// The page theme and warmth for one part of the day.
typedef ScheduledLook = ({PageTheme pageTheme, double warmth});

enum ScheduleMode {
  times('Set times'),
  sunset('Sunrise and sunset');

  const ScheduleMode(this.label);
  final String label;
}

/// Sunrise or sunset on a place's local date, or whether the sun stays up
/// ([SunAllDay.up]) or down all day.
sealed class SunEvent {}

class SunAt extends SunEvent {
  SunAt(this.at);
  final DateTime at;
}

class SunAllDay extends SunEvent {
  SunAllDay(this.up);
  final bool up;
}

double _rad(double deg) => deg * math.pi / 180;
double _deg(double rad) => rad * 180 / math.pi;
double _mod(double n, double m) => ((n % m) + m) % m;

/// Sunrise or sunset for [lat], [lon] on the local calendar day [year],
/// [month], [day], by the Almanac for Computers (1990) method: within a
/// minute or two away from the poles.
SunEvent sunEvent(
  double lat,
  double lon,
  int year,
  int month,
  int day, {
  required bool rising,
}) {
  final midnight = DateTime.utc(year, month, day);
  final n = midnight.difference(DateTime.utc(year)).inDays + 1;
  final lngHour = lon / 15;
  final local = rising ? 6 : 18;
  final t = n + (local - lngHour) / 24;
  final m = 0.9856 * t - 3.289;
  final l = _mod(
    m + 1.916 * math.sin(_rad(m)) + 0.020 * math.sin(_rad(2 * m)) + 282.634,
    360,
  );
  var ra = _mod(_deg(math.atan(0.91764 * math.tan(_rad(l)))), 360);
  ra = (ra + (l / 90).floor() * 90 - (ra / 90).floor() * 90) / 15;
  final sinDec = 0.39782 * math.sin(_rad(l));
  final cosDec = math.cos(math.asin(sinDec));
  final cosH =
      (math.cos(_rad(90.833)) - sinDec * math.sin(_rad(lat))) /
      (cosDec * math.cos(_rad(lat)));
  if (cosH > 1) return SunAllDay(false);
  if (cosH < -1) return SunAllDay(true);
  final h = (rising ? 360 - _deg(math.acos(cosH)) : _deg(math.acos(cosH))) / 15;
  var ut = _mod(h + ra - 0.06571 * t - 6.622 - lngHour, 24);
  // Back onto the place's own day: a sunrise in Sydney is the evening before
  // in UTC.
  ut += 24 * ((local - lngHour - ut) / 24).round();
  return SunAt(midnight.add(Duration(microseconds: (ut * 3600e6).round())));
}

/// Switches the page theme and warmth between a day and a night look.
@immutable
class ThemeSchedule {
  const ThemeSchedule({
    this.mode = ScheduleMode.times,
    required this.day,
    required this.night,
    this.dayAt = ReadingDefaults.scheduleDayAt,
    this.nightAt = ReadingDefaults.scheduleNightAt,
    this.place,
  });

  /// A new schedule.
  factory ThemeSchedule.start() => ThemeSchedule(
    day: (
      pageTheme: PageTheme.values.byName(ReadingDefaults.scheduleDay.pageTheme),
      warmth: ReadingDefaults.scheduleDay.warmth,
    ),
    night: (
      pageTheme: PageTheme.values.byName(
        ReadingDefaults.scheduleNight.pageTheme,
      ),
      warmth: ReadingDefaults.scheduleNight.warmth,
    ),
  );

  final ScheduleMode mode;
  final ScheduledLook day;
  final ScheduledLook night;

  /// Local times as HH:MM, for [ScheduleMode.times].
  final String dayAt;
  final String nightAt;

  /// For [ScheduleMode.sunset]: one the reader picked.
  final Place? place;

  bool get _bySun => mode == ScheduleMode.sunset && place != null;

  static int _minutes(String clock) {
    final [h, m] = clock.split(':').map(int.parse).toList();
    return h * 60 + m;
  }

  /// Sunrises (true) and sunsets around [now], oldest first; or whether the
  /// sun stays up all day.
  Object _sunChanges(DateTime now) {
    final changes = <(DateTime, bool)>[];
    bool? allDay;
    final place = this.place!;
    for (final offset in [-1, 0, 1]) {
      final date = now.toUtc().add(Duration(days: offset));
      for (final rising in [true, false]) {
        switch (sunEvent(
          place.lat,
          place.lon,
          date.year,
          date.month,
          date.day,
          rising: rising,
        )) {
          case SunAt(:final at):
            changes.add((at, rising));
          case SunAllDay(:final up):
            if (offset == 0) allDay = up;
        }
      }
    }
    if (changes.isEmpty && allDay != null) return allDay;
    return changes..sort((a, b) => a.$1.compareTo(b.$1));
  }

  /// Whether it's night at [now].
  bool isNight(DateTime now) {
    if (_bySun) {
      final changes = _sunChanges(now);
      if (changes is bool) return !changes;
      final list = changes as List<(DateTime, bool)>;
      final past = list.where((c) => !c.$1.isAfter(now));
      // Polar summer or winter edges: before the first change, its opposite.
      return past.isEmpty ? list.first.$2 : !past.last.$2;
    }
    final local = now.toLocal();
    final at = local.hour * 60 + local.minute;
    final day = _minutes(dayAt), night = _minutes(nightAt);
    if (day == night) return false;
    return day < night ? at < day || at >= night : at >= night && at < day;
  }

  /// When the schedule next switches after [now], if it does within a day.
  DateTime? nextChange(DateTime now) {
    if (_bySun) {
      final changes = _sunChanges(now);
      if (changes is bool) return null;
      for (final (at, _) in changes as List<(DateTime, bool)>) {
        if (at.isAfter(now)) return at;
      }
      return null;
    }
    if (dayAt == nightAt) return null;
    final local = now.toLocal();
    final minutes = _minutes(isNight(now) ? dayAt : nightAt);
    var next = DateTime(local.year, local.month, local.day, 0, minutes);
    if (!next.isAfter(local)) {
      next = DateTime(local.year, local.month, local.day + 1, 0, minutes);
    }
    return next;
  }

  /// The look in effect at [now].
  ScheduledLook lookAt(DateTime now) => isNight(now) ? night : day;

  ThemeSchedule copyWith({
    ScheduleMode? mode,
    ScheduledLook? day,
    ScheduledLook? night,
    String? dayAt,
    String? nightAt,
    Place? place,
  }) => ThemeSchedule(
    mode: mode ?? this.mode,
    day: day ?? this.day,
    night: night ?? this.night,
    dayAt: dayAt ?? this.dayAt,
    nightAt: nightAt ?? this.nightAt,
    place: place ?? this.place,
  );

  Map<String, Object> toJson() => {
    'mode': mode.name,
    'day': {'pageTheme': day.pageTheme.name, 'warmth': day.warmth},
    'night': {'pageTheme': night.pageTheme.name, 'warmth': night.warmth},
    'dayAt': dayAt,
    'nightAt': nightAt,
    if (place case final p?)
      'place': {'name': p.name, 'lat': p.lat, 'lon': p.lon},
  };

  /// A schedule as the server accepts it, or null.
  static ThemeSchedule? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final clock = RegExp(r'^([01][0-9]|2[0-3]):[0-5][0-9]$');
    String? time(Object? v) => v is String && clock.hasMatch(v) ? v : null;
    double? within(Object? v, double lo, double hi) =>
        v is num && v >= lo && v <= hi ? v.toDouble() : null;
    ScheduledLook? look(Object? v) {
      if (v is! Map) return null;
      final theme = PageTheme.values
          .where((t) => t != PageTheme.auto && t.name == v['pageTheme'])
          .firstOrNull;
      final warmth = within(
        v['warmth'],
        ReadingDefaults.warmthMin,
        ReadingDefaults.warmthMax,
      );
      return theme == null || warmth == null
          ? null
          : (pageTheme: theme, warmth: warmth);
    }

    final mode = ScheduleMode.values
        .where((m) => m.name == raw['mode'])
        .firstOrNull;
    final day = look(raw['day']), night = look(raw['night']);
    final dayAt = time(raw['dayAt']), nightAt = time(raw['nightAt']);
    final p = raw['place'];
    Place? place;
    if (p is Map) {
      final name = p['name'];
      final lat = within(p['lat'], -90, 90), lon = within(p['lon'], -180, 180);
      if (name is String && name.length <= 80 && lat != null && lon != null) {
        place = (name: name, lat: lat, lon: lon);
      }
    }
    if (mode == null ||
        day == null ||
        night == null ||
        dayAt == null ||
        nightAt == null ||
        (mode == ScheduleMode.sunset && place == null)) {
      return null;
    }
    return ThemeSchedule(
      mode: mode,
      day: day,
      night: night,
      dayAt: dayAt,
      nightAt: nightAt,
      place: place,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ThemeSchedule &&
      toJson().toString() == other.toJson().toString();

  @override
  int get hashCode => toJson().toString().hashCode;
}
