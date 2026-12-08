import 'package:material_ui/material_ui.dart';

import '../theme/misbar_theme.dart';

class MisbarBadge extends StatelessWidget {
  const MisbarBadge({
    super.key,
    required this.label,
    this.bg,
    this.fg,
    this.border,
  });

  final String label;
  final Color? bg;
  final Color? fg;
  final Color? border;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    final effBg = bg ?? p.accentBg;
    final effFg = fg ?? p.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: effBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border ?? effBg),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: effFg,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class MisbarButton extends StatelessWidget {
  const MisbarButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.danger = false,
    this.warning = false,
    this.icon,
    this.compact = false,
    this.loading = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool danger;
  final bool warning;
  final IconData? icon;
  final bool compact;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final p = MisbarPalette.of(context);
    Color bg = p.bgElevated;
    Color fg = p.textPrimary;
    Color border = p.borderStrong;

    if (primary) {
      bg = p.accent;
      fg = p.accentText;
      border = p.accent;
    } else if (danger) {
      bg = p.dangerBg;
      fg = p.danger;
      border = p.danger.withValues(alpha: 0.45);
    } else if (warning) {
      bg = p.warningBg;
      fg = p.warning;
      border = p.warning.withValues(alpha: 0.45);
    }

    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        side: BorderSide(color: border),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 16,
          vertical: compact ? 8 : 12,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading) ...[
            SizedBox(
              width: compact ? 14 : 16,
              height: compact ? 14 : 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: fg),
            ),
            const SizedBox(width: 6),
          ] else if (icon != null) ...[
            Icon(icon, size: compact ? 15 : 17),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 11.5 : 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
