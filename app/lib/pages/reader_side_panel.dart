import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// How wide a panel beside the page is (backlog R1.1, TAB-9). One width for
/// every panel, so moving between them doesn't reflow the page.
const readerPanelWidth = 340.0;

/// The surface of a panel beside the page on a wide screen: reading
/// settings, contents and reading marks, search in book. It runs the full
/// height, under the status bar, with a line between it and the page.
class ReaderSidePanel extends StatelessWidget {
  const ReaderSidePanel({super.key, required this.label, required this.child});

  /// What a screen reader calls the panel.
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.sheet,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: BorderDirectional(start: BorderSide(color: c.sheetBorder)),
        ),
        child: SafeArea(
          left: false,
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: label,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// The Done button that closes a panel, or a sheet with no [onClose].
class PanelDone extends StatelessWidget {
  const PanelDone({super.key, this.onClose});

  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onClose ?? () => Navigator.pop(context),
    child: Text(
      'Done',
      style: PaperText.nav.copyWith(color: context.colors.accent),
    ),
  );
}
