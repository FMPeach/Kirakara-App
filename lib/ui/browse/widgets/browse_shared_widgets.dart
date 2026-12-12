part of '../../screens/browse_screen.dart';

class _BackButton extends StatelessWidget {
  const _BackButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.chevron_left, size: 26),
        label: const Text(
          '返回',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
        ),
        style: KiraButtonStyles.console(
          background: KiraColors.surface2,
          foreground: KiraColors.cream,
          radius: KiraRadii.md,
          padding: const EdgeInsets.symmetric(horizontal: 16),
        ),
      ),
    );
  }
}

class _AvatarLetter extends StatelessWidget {
  const _AvatarLetter({
    required this.text,
    required this.size,
    this.fontSize,
  });

  final String text;
  final double size;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final name = text.trim();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: KiraColors.surface2,
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0x52528ae6),
            Color(0x52c95d8a),
          ],
        ),
        borderRadius: BorderRadius.circular(KiraRadii.md),
        border: Border.all(color: KiraColors.lineStrong),
      ),
      child: Text(
        name.isEmpty ? '?' : name.characters.first,
        style: TextStyle(
          color: KiraColors.cream,
          fontSize: fontSize ?? size * 0.42,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: KiraColors.amberSoft,
        borderRadius: BorderRadius.circular(KiraRadii.sm),
        border: Border.all(color: KiraColors.amberBorder),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          text,
          style: const TextStyle(
            color: KiraColors.amber,
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        text,
        style: const TextStyle(
          color: KiraColors.muted,
          fontSize: 20,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

IconData _categoryIcon(String name) {
  return switch (name) {
    '热门' => Icons.local_fire_department,
    '动画' => Icons.auto_awesome,
    'VOCALOID' => Icons.smart_toy,
    '东方' => Icons.nights_stay,
    '经典' => Icons.star,
    '角色歌' => Icons.person,
    _ => Icons.library_music,
  };
}

BoxDecoration _panelDecoration() => KiraDecorations.panel();

BoxDecoration _cardDecoration() => KiraDecorations.card();
