import 'package:flutter/material.dart';

class KiraColors {
  // ── Surface Hierarchy (Dark Flat 2.0 / Dark Stage Console) ──
  static const bgOuter = Color(0xff060709);
  static const bg = Color(0xff0c0d10);
  static const page = Color(0xff0c0d10);
  static const sidebar = Color(0xff111318);
  static const surface = Color(0xff16181e);
  static const surface2 = Color(0xff1d2028);
  static const surface3 = Color(0xff252933);
  static const surfaceHover = Color(0xff2a2f3b);
  static const surfaceActive = Color(0xff171a20);

  // ── Borders & Highlights ──
  static const borderSubtle = Color(0x0fffffff);
  static const line = Color(0x1cffffff);
  static const lineStrong = Color(0x30ffffff);
  static const highlightTop = Color(0x0fffffff);
  static const highlightTopStrong = Color(0x1affffff);

  // ── Typography ──
  static const text = Color(0xfff2efe9);
  static const cream = Color(0xfff2efe9);
  static const textSecondary = Color(0xffb4b1aa);
  static const muted = Color(0xff7c7b77);
  static const textDisabled = Color(0xff52545c);

  // ── Restrained Accents ──
  static const red = Color(0xffd9463e);
  static const redDark = Color(0xff9d231e);
  static const accentHover = Color(0xffe3544c);
  static const accentPressed = Color(0xffbe3730);
  static const accentSoft = Color(0x21d9463e);
  static const accentBorder = Color(0x70d9463e);

  static const amber = Color(0xffdfa844);
  static const amberSoft = Color(0x1fdfa844);
  static const amberBorder = Color(0x47dfa844);

  static const teal = Color(0xff28b892);
  static const tealSoft = Color(0x1f28b892);
  static const tealBorder = Color(0x4d28b892);

  static const blue = Color(0xff528ae6);
  static const blueSoft = Color(0x21528ae6);
  static const blueBorder = Color(0x61528ae6);

  static const cyan = Color(0xff1ea6b5);

  static const pink = Color(0xffc95d8a);
  static const pinkSoft = Color(0x21c95d8a);
  static const pinkBorder = Color(0x61c95d8a);

  static const violet = Color(0xff7c65d6);
  static const violetSoft = Color(0x217c65d6);
  static const violetBorder = Color(0x617c65d6);

  static const orange = Color(0xffc97336);
}

abstract final class KiraRadii {
  static const sm = 5.0;
  static const md = 7.0;
  static const lg = 10.0;
}

abstract final class KiraShadows {
  static const panel = <BoxShadow>[
    BoxShadow(
      color: Color(0x57000000),
      blurRadius: 24,
      offset: Offset(0, 8),
    ),
    BoxShadow(
      color: Color(0x3d000000),
      blurRadius: 2,
      offset: Offset(0, 1),
    ),
  ];

  static const control = <BoxShadow>[
    BoxShadow(
      color: Color(0x38000000),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const modal = <BoxShadow>[
    BoxShadow(
      color: Color(0x9e000000),
      blurRadius: 64,
      offset: Offset(0, 24),
    ),
  ];
}

abstract final class KiraDecorations {
  static BoxDecoration panel({
    Color color = KiraColors.surface,
    Color borderColor = KiraColors.line,
    double radius = KiraRadii.lg,
    bool shadow = true,
  }) {
    final topTint = Color.lerp(color, Colors.white, 0.03) ?? color;
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.08, 1.0],
        colors: [topTint, color, color],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor),
      boxShadow: shadow ? KiraShadows.panel : null,
    );
  }

  static BoxDecoration card({
    Color color = KiraColors.surface2,
    Color borderColor = KiraColors.borderSubtle,
    double radius = KiraRadii.md,
  }) {
    return BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor),
    );
  }

  static BoxDecoration recessed({
    Color color = KiraColors.bg,
    Color borderColor = KiraColors.line,
    double radius = KiraRadii.md,
  }) {
    return BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: borderColor),
    );
  }
}

abstract final class KiraButtonStyles {
  static ButtonStyle console({
    Color background = KiraColors.surface2,
    Color hoverBackground = KiraColors.surfaceHover,
    Color pressedBackground = KiraColors.surfaceActive,
    Color foreground = KiraColors.cream,
    Color borderColor = KiraColors.line,
    Color hoverBorderColor = KiraColors.lineStrong,
    double radius = KiraRadii.md,
    EdgeInsetsGeometry? padding,
    AlignmentGeometry? alignment,
  }) {
    return ButtonStyle(
      alignment: alignment,
      padding: padding != null ? WidgetStatePropertyAll(padding) : null,
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return background.withValues(alpha: 0.45);
        }
        if (states.contains(WidgetState.pressed)) return pressedBackground;
        if (states.contains(WidgetState.hovered)) return hoverBackground;
        return background;
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return foreground.withValues(alpha: 0.42);
        }
        if (states.contains(WidgetState.hovered)) {
          return Color.lerp(foreground, KiraColors.cream, 0.25) ?? foreground;
        }
        return foreground;
      }),
      overlayColor: const WidgetStatePropertyAll(Color(0x0dffffff)),
      side: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return const BorderSide(color: KiraColors.borderSubtle);
        }
        if (states.contains(WidgetState.hovered)) {
          return BorderSide(color: hoverBorderColor);
        }
        return BorderSide(color: borderColor);
      }),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
    );
  }

  static ButtonStyle primary({
    double radius = KiraRadii.md,
    EdgeInsetsGeometry? padding,
  }) {
    return ButtonStyle(
      padding: padding != null ? WidgetStatePropertyAll(padding) : null,
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return KiraColors.red.withValues(alpha: 0.42);
        }
        if (states.contains(WidgetState.pressed)) {
          return KiraColors.accentPressed;
        }
        if (states.contains(WidgetState.hovered)) {
          return KiraColors.accentHover;
        }
        return KiraColors.red;
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return Colors.white.withValues(alpha: 0.45);
        }
        return Colors.white;
      }),
      overlayColor: const WidgetStatePropertyAll(Color(0x18ffffff)),
      side: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return const BorderSide(color: KiraColors.borderSubtle);
        }
        return const BorderSide(color: Color(0x29ffffff));
      }),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      ),
    );
  }
}

ThemeData buildKirakaraTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: KiraColors.bgOuter,
    colorScheme: base.colorScheme.copyWith(
      primary: KiraColors.red,
      secondary: KiraColors.amber,
      surface: KiraColors.surface,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: KiraColors.text,
      displayColor: KiraColors.text,
      fontFamily: 'Microsoft YaHei UI',
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'Microsoft YaHei',
        'Noto Sans CJK SC',
        'Noto Sans CJK JP',
        'Yu Gothic UI',
        'Yu Gothic',
        'Segoe UI',
      ],
    ),
  );
}
