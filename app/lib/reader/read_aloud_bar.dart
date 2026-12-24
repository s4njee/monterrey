import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';
import 'read_aloud.dart';
import 'read_aloud_rules.dart';

/// Read aloud's controls, above the reader's footer (backlog B15.5): the same
/// ones as the web reader's bar.
class ReadAloudBar extends StatelessWidget {
  const ReadAloudBar(this.aloud, {super.key});

  final ReadAloud aloud;

  static String _speed(double speed) =>
      '${speed == speed.roundToDouble() ? speed.round() : speed}×';

  static String _timer(SleepTimer? timer) => switch (timer) {
    null => 'Off',
    SleepAfter(:final minutes) => '$minutes minutes',
    SleepAtChapterEnd() => 'End of chapter',
  };

  /// Voices of one name are told apart by their language.
  String _voice(BookVoice voice) =>
      aloud.voices.where((other) => other.name == voice.name).length > 1
      ? '${voice.name} (${voice.language})'
      : voice.name;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: aloud,
    builder: (context, _) {
      final c = context.colors;
      if (aloud.error case final String error) {
        return Semantics(
          liveRegion: true,
          child: Row(
            children: [
              Expanded(child: Text(error, style: PaperText.status)),
              TextButton(onPressed: aloud.dismiss, child: const Text('Close')),
            ],
          ),
        );
      }
      if (!aloud.on) return const SizedBox.shrink();
      final playing = aloud.status == AloudStatus.playing;
      final voice = aloud.voices
          .where((one) => one.id == aloud.voice)
          .firstOrNull;
      return Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Read aloud',
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            IconButton(
              tooltip: 'Previous sentence',
              icon: const Icon(Icons.skip_previous),
              onPressed: () => unawaited(aloud.step(false)),
            ),
            IconButton(
              tooltip: playing ? 'Pause reading' : 'Go on reading',
              icon: Icon(playing ? Icons.pause : Icons.play_arrow),
              color: c.accent,
              onPressed: () => unawaited(aloud.toggle()),
            ),
            IconButton(
              tooltip: 'Next sentence',
              icon: const Icon(Icons.skip_next),
              onPressed: () => unawaited(aloud.step(true)),
            ),
            _Choice(
              name: 'Speed',
              value: _speed(aloud.speed),
              choices: [
                for (final speed in aloudSpeeds)
                  (
                    _speed(speed),
                    speed == aloud.speed,
                    () => unawaited(aloud.setSpeed(speed)),
                  ),
              ],
            ),
            if (!aloud.narrated && voice != null)
              _Choice(
                name: 'Voice',
                value: _voice(voice),
                choices: [
                  for (final one in aloud.voices)
                    (
                      _voice(one),
                      one.id == aloud.voice,
                      () => unawaited(aloud.setVoice(one.id)),
                    ),
                ],
              ),
            _Choice(
              name: 'Sleep timer',
              value: _timer(aloud.timer),
              choices: [
                for (final timer in [
                  null,
                  for (final minutes in aloudTimers) SleepAfter(minutes),
                  const SleepAtChapterEnd(),
                ])
                  (
                    _timer(timer),
                    timer == aloud.timer,
                    () => aloud.setTimer(timer),
                  ),
              ],
            ),
            IconButton(
              tooltip: 'Stop reading',
              icon: const Icon(Icons.close),
              onPressed: () => unawaited(aloud.stop()),
            ),
          ],
        ),
      );
    },
  );
}

/// A choice shown by its value, with its name under it.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.name,
    required this.value,
    required this.choices,
  });

  final String name;
  final String value;
  final List<(String, bool, VoidCallback)> choices;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PopupMenuButton<VoidCallback>(
      tooltip: '',
      onSelected: (choose) => choose(),
      itemBuilder: (_) => [
        for (final (label, chosen, choose) in choices)
          CheckedPopupMenuItem(
            value: choose,
            checked: chosen,
            child: Text(label),
          ),
      ],
      child: Semantics(
        button: true,
        label: name,
        value: value,
        excludeSemantics: true,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, maxWidth: 180),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PaperText.status.copyWith(color: c.ink),
                ),
                Text(
                  name,
                  style: PaperText.status.copyWith(color: c.textTertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
