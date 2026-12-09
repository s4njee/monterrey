import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';

abstract interface class ReaderEngine {
  int get pageCount;
  Widget view();
  Future<void> seek(int page);
  Future<void> goTo(Json locator);
  Future<void> jump(Chapter chapter);

  /// Whether pages run right to left, so a tap on the left turns forward.
  bool get rtl;

  /// Whether a tap at a side of the page turns it (paged, not scrolling).
  bool get tapTurns;

  /// Completes once the first page is on screen.
  Future<void> get shown;

  /// Applies the reading settings; [textScale] is the system text scale, which
  /// sets the text size until the reader picks one.
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  );
  Future<void> close();
}
