import 'package:flutter/material.dart';

import '../theme/kirakara_theme.dart';

class KtvIconButton extends StatelessWidget {
  const KtvIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.label,
    this.active = false,
    this.foregroundColor,
    this.width,
  });

  final IconData icon;
  final String? label;
  final VoidCallback? onPressed;
  final bool active;
  final Color? foregroundColor;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final isTealAccent = !active && foregroundColor == KiraColors.teal;
    final style = active
        ? KiraButtonStyles.primary(
            radius: KiraRadii.md,
            padding: const EdgeInsets.symmetric(horizontal: 18),
          )
        : KiraButtonStyles.console(
            background:
                isTealAccent ? const Color(0xff1b272a) : KiraColors.surface2,
            hoverBackground:
                isTealAccent ? const Color(0xff213034) : KiraColors.surfaceHover,
            foreground: foregroundColor ?? KiraColors.cream,
            borderColor:
                isTealAccent ? KiraColors.tealBorder : KiraColors.line,
            hoverBorderColor:
                isTealAccent ? KiraColors.teal : KiraColors.lineStrong,
            radius: KiraRadii.md,
            padding: const EdgeInsets.symmetric(horizontal: 18),
          );

    return SizedBox(
      width: width,
      height: 80,
      child: FilledButton(
        onPressed: onPressed,
        style: style,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 28,
              color: active
                  ? Colors.white
                  : foregroundColor ?? KiraColors.textSecondary,
            ),
            if (label != null) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  label!,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SquareIconButton extends StatelessWidget {
  const SquareIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.size = 58,
    this.background = KiraColors.surface3,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: IconButton.filled(
        onPressed: onPressed,
        icon: Icon(icon, size: size * 0.50),
        style: KiraButtonStyles.console(
          background: background,
          foreground: KiraColors.textSecondary,
          radius: KiraRadii.md,
          padding: EdgeInsets.zero,
        ),
      ),
    );
  }
}
