part of '../../screens/controller_screen.dart';

class _LeftPane extends StatelessWidget {
  const _LeftPane({
    required this.previewKey,
    required this.onExpand,
    required this.playbackService,
    required this.castService,
    required this.stageRenderer,
    required this.previewInfo,
  });

  final GlobalKey previewKey;
  final VoidCallback? onExpand;
  final PlaybackService playbackService;
  final CastService castService;
  final StageRenderer stageRenderer;
  final Widget previewInfo;

  @override
  Widget build(BuildContext context) {
    final state = playbackService.state;
    final song = state.currentSong;
    final castActive = Platform.isIOS
        ? castService.isCasting
        : castService.state != CastState.idle;
    return LayoutBuilder(
      builder: (context, constraints) {
        const songStripHeight = 148.0;
        const stageGap = 22.0;
        final availableStageHeight =
            constraints.maxHeight - songStripHeight - stageGap;
        final maxStageHeight =
            availableStageHeight < 0 ? 0.0 : availableStageHeight;
        final stageHeight = maxStageHeight;

        return Column(
          children: [
            SizedBox(
              width: double.infinity,
              height: stageHeight,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(KiraRadii.lg),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(KiraRadii.lg),
                  border: Border.all(color: KiraColors.lineStrong),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (onExpand != null)
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onDoubleTap: onExpand,
                        ),
                      ),
                    AspectRatio(
                      aspectRatio: 16 / 9,
                      child: castActive
                          ? Stack(
                              fit: StackFit.expand,
                              children: [
                                _CastStagePlaceholder(castService: castService),
                                previewInfo,
                              ],
                            )
                          : StagePreviewHost(
                              key: previewKey,
                              playbackService: playbackService,
                              stageRenderer: stageRenderer,
                              overlays: [
                                if (!state.isPlaying)
                                  Center(
                                    child: FilledButton(
                                      onPressed: playbackService.play,
                                      style: FilledButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xeb1d2028),
                                        foregroundColor: KiraColors.cream,
                                        shape: const CircleBorder(
                                          side: BorderSide(
                                            color: Color(0x3dffffff),
                                          ),
                                        ),
                                        fixedSize: const Size(116, 116),
                                      ),
                                      child: const Icon(
                                        Icons.play_arrow,
                                        size: 54,
                                      ),
                                    ),
                                  ),
                                previewInfo,
                                if (onExpand != null)
                                  Positioned(
                                    right: 16,
                                    bottom: 16,
                                    child: IconButton.filled(
                                      tooltip: '全屏预览  F',
                                      icon: const Icon(Icons.fullscreen),
                                      iconSize: 38,
                                      style: IconButton.styleFrom(
                                        minimumSize: Platform.isIOS
                                            ? const Size.square(84)
                                            : null,
                                        backgroundColor: Colors.black45,
                                        foregroundColor: Colors.white,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                      ),
                                      onPressed: onExpand,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: stageGap),
            SizedBox(
              height: songStripHeight,
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      decoration: KiraDecorations.panel(),
                      child: Row(
                        children: [
                          _SongCover(song: song, size: 98),
                          const SizedBox(width: 22),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  song?.title ?? '等待点歌',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: KiraColors.cream,
                                    fontSize: 40,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  song?.artist?.name ?? '请从右侧或手机加入歌曲',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: KiraColors.textSecondary,
                                    fontSize: 21,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 22),
                  Container(
                    width: 268,
                    padding: const EdgeInsets.all(19),
                    decoration: KiraDecorations.panel(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '升降 Key',
                          style: TextStyle(
                            color: KiraColors.muted,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        Row(
                          children: [
                            SquareIconButton(
                              icon: Icons.remove,
                              background: KiraColors.surface2,
                              onPressed: () => playbackService.transposeBy(-1),
                            ),
                            Expanded(
                              child: Text(
                                state.key > 0
                                    ? '+${state.key}'
                                    : '${state.key}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: KiraColors.amber,
                                  fontSize: 48,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                            SquareIconButton(
                              icon: Icons.add,
                              background: KiraColors.surface2,
                              onPressed: () => playbackService.transposeBy(1),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _CastStagePlaceholder extends StatelessWidget {
  const _CastStagePlaceholder({
    required this.castService,
  });

  final CastService castService;

  @override
  Widget build(BuildContext context) {
    final url = castService.mpegTsUrl;
    final isStarting = castService.state == CastState.searching;
    return DecoratedBox(
      decoration: const BoxDecoration(color: Colors.black),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cast_connected,
              color: KiraColors.amber,
              size: 64,
            ),
            const SizedBox(height: 18),
            const Text(
              'Stage 正在投屏输出',
              style: TextStyle(
                color: KiraColors.cream,
                fontSize: 30,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 9),
            Text(
              isStarting ? '正在准备输出链路' : url ?? '主控预览已暂停',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: KiraColors.muted,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RightPane extends StatelessWidget {
  const _RightPane({
    required this.onPanel,
  });

  final ValueChanged<String> onPanel;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: _MenuCard(
            title: '歌名点歌',
            subtitle: '按歌曲标题、编号或作品名查找',
            chips: const ['拼音', '编号', '收藏'],
            icon: Icons.music_note,
            accentColor: KiraColors.red,
            primaryCard: true,
            onTap: () => onPanel('歌名点歌'),
          ),
        ),
        const SizedBox(height: 22),
        Expanded(
          child: _MenuCard(
            title: '歌手点歌',
            subtitle: '按歌手、社团、角色或声库筛选',
            chips: const ['歌手', '社团', '声库'],
            icon: Icons.mic_external_on,
            accentColor: KiraColors.blue,
            onTap: () => onPanel('歌手点歌'),
          ),
        ),
        const SizedBox(height: 22),
        Expanded(
          child: _MenuCard(
            title: '分类点歌',
            subtitle: '热门、动画、同人、VOCALOID',
            chips: const ['热门', '动画', '同人', 'VOCALOID'],
            icon: Icons.library_music,
            accentColor: KiraColors.pink,
            onTap: () => onPanel('分类点歌'),
          ),
        ),
        const SizedBox(height: 22),
        SizedBox(
          height: 148,
          child: Row(
            children: [
              Expanded(
                child: _SmallMenuCard(
                  title: '外链点歌',
                  icon: Icons.link,
                  accentColor: KiraColors.violet,
                  onTap: () => onPanel('外链点歌'),
                ),
              ),
              const SizedBox(width: 22),
              SizedBox(
                width: 148,
                child: _SmallMenuCard(
                  title: '排行榜',
                  icon: Icons.emoji_events,
                  accentColor: KiraColors.amber,
                  compact: true,
                  onTap: () => onPanel('排行榜'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _MenuCard extends StatelessWidget {
  const _MenuCard({
    required this.title,
    required this.subtitle,
    required this.chips,
    required this.icon,
    required this.accentColor,
    required this.onTap,
    this.primaryCard = false,
  });

  final String title;
  final String subtitle;
  final List<String> chips;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;
  final bool primaryCard;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KiraRadii.lg),
        hoverColor: const Color(0x0cffffff),
        highlightColor: const Color(0x10ffffff),
        child: Ink(
          decoration: BoxDecoration(
            color: KiraColors.surface,
            borderRadius: BorderRadius.circular(KiraRadii.lg),
            border: Border.all(
              color: primaryCard
                  ? accentColor.withValues(alpha: 0.30)
                  : KiraColors.line,
            ),
            boxShadow: KiraShadows.panel,
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(KiraRadii.lg),
                    gradient: RadialGradient(
                      center: const Alignment(-0.95, 0),
                      radius: 1.05,
                      stops: const [0.0, 0.65],
                      colors: [
                        accentColor.withValues(alpha: primaryCard ? 0.11 : 0.08),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
              const Positioned(
                left: KiraRadii.lg,
                right: KiraRadii.lg,
                top: 0,
                height: 1,
                child: ColoredBox(color: KiraColors.highlightTop),
              ),
              Positioned(
                left: 0,
                top: 14,
                bottom: 14,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.88),
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(3),
                    ),
                  ),
                  child: const SizedBox(width: 4),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 0, 34, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: KiraColors.cream,
                              fontSize: 50,
                              height: 1,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 11),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: KiraColors.textSecondary,
                              fontSize: 19,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 15),
                          Wrap(
                            spacing: 8,
                            runSpacing: 5,
                            children: [
                              for (final chip in chips)
                                Container(
                                  height: 30,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0x0dffffff),
                                    borderRadius:
                                        BorderRadius.circular(KiraRadii.sm),
                                    border: Border.all(
                                      color: KiraColors.borderSubtle,
                                    ),
                                  ),
                                  child: Center(
                                    widthFactor: 1,
                                    child: Text(
                                      chip,
                                      style: const TextStyle(
                                        color: KiraColors.textSecondary,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 22),
                    Icon(
                      icon,
                      size: 56,
                      color: accentColor.withValues(alpha: 0.90),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmallMenuCard extends StatelessWidget {
  const _SmallMenuCard({
    required this.title,
    required this.icon,
    required this.accentColor,
    required this.onTap,
    this.compact = false,
  });

  final String title;
  final IconData icon;
  final Color accentColor;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KiraRadii.lg),
        hoverColor: const Color(0x0cffffff),
        highlightColor: const Color(0x10ffffff),
        child: Ink(
          decoration: BoxDecoration(
            color: KiraColors.surface,
            borderRadius: BorderRadius.circular(KiraRadii.lg),
            border: Border.all(color: KiraColors.line),
            boxShadow: KiraShadows.panel,
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(KiraRadii.lg),
                    gradient: RadialGradient(
                      center: compact
                          ? const Alignment(0, -0.95)
                          : const Alignment(-0.95, 0),
                      radius: 1.05,
                      stops: const [0.0, 0.70],
                      colors: [
                        accentColor.withValues(alpha: 0.09),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
              const Positioned(
                left: KiraRadii.lg,
                right: KiraRadii.lg,
                top: 0,
                height: 1,
                child: ColoredBox(color: KiraColors.highlightTop),
              ),
              if (compact)
                Positioned(
                  top: 0,
                  left: 20,
                  right: 20,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.85),
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(3),
                      ),
                    ),
                    child: const SizedBox(height: 4),
                  ),
                )
              else
                Positioned(
                  left: 0,
                  top: 14,
                  bottom: 14,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.85),
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(3),
                      ),
                    ),
                    child: const SizedBox(width: 4),
                  ),
                ),
              Center(
                child: compact
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 32, color: accentColor),
                          const SizedBox(height: 9),
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: KiraColors.cream,
                              fontSize: 21,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 34, color: accentColor),
                          const SizedBox(width: 14),
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: KiraColors.cream,
                                fontSize: 34,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SongCover extends StatelessWidget {
  const _SongCover({
    required this.song,
    required this.size,
  });

  final Song? song;
  final double size;

  @override
  Widget build(BuildContext context) {
    final coverAsset = song?.assets.cast<MediaAsset?>().firstWhere(
          (a) => a?.type == MediaAssetType.cover,
          orElse: () => null,
        );
    final coverPath = coverAsset?.cachedPath;
    // 构建期间不做同步文件检查：Image.file 自带 errorBuilder，缺图会回退占位图。
    final hasCover = coverPath != null && coverPath.isNotEmpty;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x29ffffff)),
      ),
      clipBehavior: Clip.antiAlias,
      child: hasCover
          ? Image.file(
              File(coverPath),
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) =>
                  _CoverPlaceholder(song: song, size: size),
            )
          : _CoverPlaceholder(song: song, size: size),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder({required this.song, required this.size});

  final Song? song;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = Color(song?.coverColor ?? 0xffd9463e);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(KiraColors.surface2, color, 0.22)!,
            Color.lerp(KiraColors.surface2, KiraColors.amber, 0.16)!,
          ],
        ),
      ),
      child: const Icon(
        Icons.music_note,
        color: KiraColors.textSecondary,
      ),
    );
  }
}
