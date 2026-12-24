// Small building blocks shared by the Library, Book Detail and Reader screens.
// Measurements come from design/paper-handoff/README.md.
import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Uppercase tracked label, e.g. "CONTINUE READING", "CONTENTS", "CHAPTER XI".
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {super.key, this.color, this.chapter = false});

  final String text;
  final Color? color;

  /// Uses the wider chapter-label tracking (.16em) instead of .12em.
  final bool chapter;

  @override
  Widget build(BuildContext context) {
    final style = chapter ? PaperText.chapterLabel : PaperText.eyebrow;
    return Text(
      text.toUpperCase(),
      style: style.copyWith(color: color ?? context.colors.textTertiary),
    );
  }
}

/// Thin rounded progress bar (card: 4px on `track`; shelf: 3px on `line`).
class PaperProgressBar extends StatelessWidget {
  const PaperProgressBar({
    super.key,
    required this.value,
    this.height = 4,
    this.trackColor,
    this.fillColor,
  });

  final double value;
  final double height;
  final Color? trackColor;
  final Color? fillColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      value: '${(value.clamp(0, 1) * 100).round()}%',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(PaperRadius.bar),
        child: SizedBox(
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: trackColor ?? c.track),
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: value.clamp(0, 1),
                child: ColoredBox(color: fillColor ?? c.accent),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pill button: primary (accent fill) or secondary (outlined).
class PillButton extends StatefulWidget {
  const PillButton.primary({super.key, required this.label, this.onPressed})
    : primary = true;
  const PillButton.secondary({super.key, required this.label, this.onPressed})
    : primary = false;

  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  State<PillButton> createState() => _PillButtonState();
}

class _PillButtonState extends State<PillButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final p = context.paper;
    final c = p.colors;
    final bg = widget.primary ? c.accent : Colors.transparent;
    final pressedBg = widget.primary ? p.pressed(c.accent) : c.surface;
    return Semantics(
      button: true,
      enabled: widget.onPressed != null,
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: EdgeInsets.symmetric(
            horizontal: widget.primary ? 24 : 18,
            vertical: 13,
          ),
          decoration: BoxDecoration(
            color: _down ? pressedBg : bg,
            borderRadius: BorderRadius.circular(PaperRadius.pill),
            border: widget.primary ? null : Border.all(color: c.lineButton),
          ),
          child: Text(
            widget.label,
            style: widget.primary
                ? PaperText.buttonPrimary.copyWith(color: c.onAccent)
                : PaperText.button.copyWith(color: c.ink),
          ),
        ),
      ),
    );
  }
}

/// 40×40 outlined circle button (search) used in the Library header.
class CircleIconButton extends StatelessWidget {
  const CircleIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 22,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: c.lineStrong),
          ),
          child: Icon(icon, size: 18, color: c.textSecondary),
        ),
      ),
    );
  }
}

/// Filled ink circle with the user's initial.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.initial});

  final String initial;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: c.ink),
      child: Text(initial, style: PaperText.avatar.copyWith(color: c.bg)),
    );
  }
}

/// Text tabs with a 2px accent underline on the active tab, over a 1px `line` rule.
class PaperTabs extends StatelessWidget {
  const PaperTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0) const SizedBox(width: PaperSpace.s24 - 8),
            Semantics(
              selected: i == selected,
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelected(i),
                child: Container(
                  // Room to tap a short word, like All.
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: i == selected ? c.accent : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Text(
                    labels[i],
                    style: PaperText.tab.copyWith(
                      color: i == selected ? c.ink : c.textTertiary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Contents-style list row: serif label left, small meta right, `line` divider,
/// `surface` background while pressed.
class PaperListRow extends StatefulWidget {
  const PaperListRow({
    super.key,
    required this.title,
    this.detail,
    this.trailing,
    this.onTap,
  });

  final String title;

  /// A quieter line under the title.
  final String? detail;
  final String? trailing;
  final VoidCallback? onTap;

  @override
  State<PaperListRow> createState() => _PaperListRowState();
}

class _PaperListRowState extends State<PaperListRow> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final row = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: _down ? c.surface : Colors.transparent,
          border: Border(bottom: BorderSide(color: c.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    style: PaperText.listItem.copyWith(color: c.ink),
                  ),
                  if (widget.detail case final detail?)
                    Text(
                      detail,
                      style: PaperText.caption.copyWith(color: c.textTertiary),
                    ),
                ],
              ),
            ),
            if (widget.trailing != null)
              Text(
                widget.trailing!,
                style: PaperText.caption.copyWith(color: c.textTertiary),
              ),
          ],
        ),
      ),
    );
    // One node for screen readers: "<title>, <trailing>, button".
    return MergeSemantics(
      child: Semantics(button: widget.onTap != null, child: row),
    );
  }
}

/// A heading that has to stay on one line: it's drawn smaller when large text
/// wouldn't fit, down to half its size, and only then cut short (B15.2).
class FittedHeading extends StatelessWidget {
  const FittedHeading(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: box.maxWidth * 2),
        child: Text(
          text,
          style: style,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ),
  );
}

/// A setting with its choice at the end of the row, or under the words when
/// large text leaves no room for both. Read out as one: the name, what it
/// does and the value (B15.1, B15.2).
class SettingTile extends StatelessWidget {
  const SettingTile({
    super.key,
    required this.title,
    required this.trailing,
    this.subtitle,
    this.leading,
    this.contentPadding,
    this.enabled = true,
  });

  final Widget title;
  final Widget trailing;
  final Widget? subtitle;
  final Widget? leading;
  final EdgeInsetsGeometry? contentPadding;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final under = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    return MergeSemantics(
      child: ListTile(
        contentPadding: contentPadding,
        leading: leading,
        enabled: enabled,
        title: title,
        subtitle: under
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ?subtitle,
                  // A long choice in a narrow window gets smaller (B5.6).
                  FittedBox(fit: BoxFit.scaleDown, child: trailing),
                ],
              )
            : subtitle,
        trailing: under ? null : trailing,
      ),
    );
  }
}
