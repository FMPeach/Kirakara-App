part of '../../screens/controller_screen.dart';

class _QueueDialog extends StatefulWidget {
  const _QueueDialog({required this.controller});

  final _ControllerScreenState controller;

  @override
  State<_QueueDialog> createState() => _QueueDialogState();
}

class _QueueDialogState extends State<_QueueDialog> {
  final _pendingScroll = ScrollController();
  final _historyScroll = ScrollController();
  late final Listenable _currentChanges;
  late final Listenable _pendingChanges;
  late final Listenable _countChanges;
  bool _showHistory = false;

  ControllerScreen get _services => widget.controller.widget;

  @override
  void initState() {
    super.initState();
    _currentChanges = Listenable.merge([
      _services.playbackService,
      _services.assetCache,
      _services.slotManager,
    ]);
    _pendingChanges = Listenable.merge([
      _services.queueService,
      _services.assetCache,
      _services.slotManager,
    ]);
    _countChanges = Listenable.merge([
      _services.queueService,
      _services.playedHistoryService,
    ]);
  }

  @override
  void dispose() {
    _pendingScroll.dispose();
    _historyScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _KiraDialog(
      title: '点歌列表',
      width: Platform.isIOS ? 740 : 680,
      scrollBody: false,
      child: SizedBox(
        height: 420,
        child: Column(
          children: [
            AnimatedBuilder(
              animation: _currentChanges,
              builder: (context, _) {
                final current = _services.playbackService.state.currentItem;
                if (current == null) return const SizedBox.shrink();
                return _QueueItemRow(
                  key: const ValueKey('queue-current'),
                  index: 0,
                  song: current.song,
                  subtitle: '${current.song.artist?.name ?? '未知'} · 正在播放',
                  isCurrent: true,
                  progress: _services.assetCache.progressForSong(current.song),
                  slotProgress: widget.controller._slotProgressForSong(
                    current.song,
                    _services.slotManager.activeSlot,
                    isCurrent: true,
                  ),
                  failed: false,
                );
              },
            ),
            AnimatedBuilder(
              animation: _countChanges,
              builder: (context, _) => SizedBox(
                height: 40,
                child: Row(
                  children: [
                    _QueueDividerTab(
                      label: '待播',
                      count: _services.queueService.items.length,
                      selected: !_showHistory,
                      onTap: () => setState(() => _showHistory = false),
                    ),
                    const SizedBox(width: 18),
                    _QueueDividerTab(
                      label: '已唱',
                      count: _services.playedHistoryService.entries.length,
                      selected: _showHistory,
                      onTap: () => setState(() => _showHistory = true),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(
                        child: Divider(height: 1, color: KiraColors.line)),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _showHistory
                  ? AnimatedBuilder(
                      key: const ValueKey('history-page'),
                      animation: _services.playedHistoryService,
                      builder: (context, _) => _historyList(),
                    )
                  : AnimatedBuilder(
                      key: const ValueKey('pending-page'),
                      animation: _pendingChanges,
                      builder: (context, _) => _pendingList(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _historyList() {
    final entries = _services.playedHistoryService.entries;
    if (entries.isEmpty) return const _QueueEmpty(message: '还没有已唱歌曲');
    return ListView.builder(
      key: const PageStorageKey('played-history'),
      controller: _historyScroll,
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return _QueueItemRow(
          key: ValueKey('history-${entry.id}'),
          index: index + 1,
          song: entry.displaySong(),
          subtitle: '${entry.artistName} · ${entry.category}',
          isCurrent: false,
          progress: null,
          failed: false,
          showDownloadStatus: false,
          onAdd: () =>
              widget.controller._requestHistorySong(entry, bump: false),
          onBump: () =>
              widget.controller._requestHistorySong(entry, bump: true),
          onDelete: () => _services.playedHistoryService.remove(entry.id),
        );
      },
    );
  }

  static String _failureDetail(String error) {
    final firstLine = error.split(RegExp(r'[\r\n]')).first;
    final reason = firstLine.replaceFirstMapped(
      RegExp(r'(下载连接失败|曲库服务器不可用|本地播放资源不存在)：.*'),
      (match) => match[1]!,
    );
    return reason.replaceAll(
      RegExp(r'(?:https?|file)://\S+', caseSensitive: false),
      '媒体服务器',
    );
  }

  Widget _pendingList() {
    final items = _services.queueService.items;
    if (items.isEmpty) return const _QueueEmpty(message: '队列为空，去点一首歌吧');
    return ListView.builder(
      key: const PageStorageKey('pending-queue'),
      controller: _pendingScroll,
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final progress = _services.assetCache.progressForSong(item.song);
        final failure = _services.queueService.itemFailure(item.id);
        final failed = failure != null || progress.hasFailed;
        final detail = failed && (Platform.isIOS || Platform.isMacOS)
            ? _failureDetail(failure?.message ?? progress.errorMessage ?? '下载失败')
            : null;
        return _QueueItemRow(
          key: ValueKey(item.id),
          index: index + 1,
          song: item.song,
          subtitle: detail ??
              '${item.song.artist?.name ?? '未知'} · ${item.song.category}',
          isCurrent: false,
          progress: progress,
          slotProgress: widget.controller._slotProgressForSong(
            item.song,
            _services.slotManager.activeSlot,
            isCurrent: false,
          ),
          failed: failed,
          playbackFailed: failure?.playback ?? false,
          onRetry:
              failed ? () => widget.controller._retryQueueItem(item) : null,
          onBump: failed
              ? null
              : () {
                  _services.queueService.bumpItemToNext(item.id);
                  _services.playbackService.refreshUpNext();
                },
          onDelete: failed
              ? null
              : () {
                  _services.queueService.remove(item.id);
                  _services.playbackService.refreshUpNext();
                },
        );
      },
    );
  }
}

class _QueueDividerTab extends StatelessWidget {
  const _QueueDividerTab({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: TextButton(
        onPressed: onTap,
        style: ButtonStyle(
          foregroundColor: _queueTabForeground(
            selected
                ? KiraColors.cream
                : KiraColors.cream.withValues(alpha: 0.38),
          ),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          animationDuration: Duration.zero,
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          minimumSize: const WidgetStatePropertyAll(Size.zero),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: SizedBox(
          height: 40,
          child: Center(
            widthFactor: 1,
            child: Text('$label $count',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                )),
          ),
        ),
      ),
    );
  }
}

WidgetStateProperty<Color> _queueTabForeground(Color color) =>
    WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) {
        return color.withValues(alpha: 0.4);
      }
      if (states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.focused)) {
        return Color.lerp(color, KiraColors.cream, 0.35)!;
      }
      return color;
    });

class _QueueEmpty extends StatelessWidget {
  const _QueueEmpty({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Center(
      child: Text(message,
          style: const TextStyle(
            color: KiraColors.muted,
            fontWeight: FontWeight.w700,
          )));
}
