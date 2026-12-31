part of 'fullscreen_preview.dart';

const _cream = Color(0xfffffcf6);
const _gold = Color(0xffffdc90);
const _divider = SizedBox(
  height: 26,
  child: VerticalDivider(width: 30, color: Colors.white30),
);

class _Controls extends StatelessWidget {
  const _Controls({required this.preview, required this.visible});

  final FullscreenPreview preview;
  final bool visible;

  PlaybackService get playback => preview.playback;

  @override
  Widget build(BuildContext context) {
    final state = playback.state;
    return LayoutBuilder(builder: (context, bounds) {
      final width =
          (bounds.maxWidth / bounds.maxHeight * 810).clamp(1240.0, 2400.0);
      return DefaultTextStyle(
        style: const TextStyle(
            color: _cream,
            fontSize: 18,
            height: 1.25,
            fontWeight: FontWeight.w500,
            shadows: [Shadow(blurRadius: 7, color: Colors.black54)]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        child: Stack(children: [
          _edge(width, Alignment.topCenter, _header(state)),
          _edge(
              width,
              Alignment.bottomCenter,
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Progress(time: preview.time),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _voice(state)),
                    _transport(state),
                    Expanded(child: _sound(state.volume)),
                  ]),
                ],
              )),
        ]),
      );
    });
  }

  Widget _edge(double width, Alignment edge, Widget child) {
    const duration = Duration(milliseconds: 160);
    final top = edge == Alignment.topCenter;
    return Positioned(
      top: top ? 0 : null,
      bottom: top ? null : 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : Offset(0, edge.y * .08),
        duration: duration,
        curve: Curves.easeOut,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: duration,
          child: FittedBox(
            child: SizedBox(
              width: width,
              child: Stack(
                children: [
                  Positioned.fill(
                      child: IgnorePointer(
                          child: DecoratedBox(
                    decoration: BoxDecoration(
                        gradient: LinearGradient(
                      begin: edge,
                      end: -edge,
                      colors: const [
                        Color(0xec05060a),
                        Color(0xb9080910),
                        Color(0x38090810),
                        Colors.transparent
                      ],
                      stops: const [0, .41, .78, 1],
                    )),
                  ))),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: width * .035).add(
                      top
                          ? const EdgeInsets.only(top: 24, bottom: 70)
                          : const EdgeInsets.only(top: 60, bottom: 24),
                    ),
                    child: child,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(PlaybackState state) {
    final song = state.currentSong;
    final next = state.upNext?.song;
    return Row(children: [
      _button('返回点歌  Esc', Icons.arrow_back_rounded, preview.onExit),
      const SizedBox(width: 16),
      Expanded(
          flex: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(song?.title ?? '等待点歌',
                  style: const TextStyle(
                      fontSize: 26, fontWeight: FontWeight.w700)),
              if (song?.artist != null)
                Text(song!.artist!.name,
                    style: const TextStyle(color: Colors.white70)),
            ],
          )),
      const SizedBox(width: 24),
      Flexible(
          child: Align(
              alignment: Alignment.centerRight,
              child: _action(
                '点歌列表',
                preview.onQueue,
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                        Text(next == null ? '点歌列表' : '下一首',
                            style: const TextStyle(
                                fontSize: 15, color: Colors.white70)),
                        Text(next?.title ?? '暂无待播歌曲',
                            style: const TextStyle(
                                fontSize: 20, fontWeight: FontWeight.w600)),
                      ])),
                  const SizedBox(width: 16),
                  const Icon(Icons.queue_music_rounded),
                ]),
              ))),
      _divider,
      _button('扫码点歌', Icons.qr_code_rounded, preview.onQr),
    ]);
  }

  Widget _voice(PlaybackState state) {
    final vocal = state.audioTrackMode == AudioTrackMode.vocal;
    final key = state.key;
    return Row(children: [
      _action(
          '切换原唱 / 伴奏',
          playback.toggleAudioTrack,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(vocal ? Icons.graphic_eq_rounded : Icons.music_note_rounded),
              const SizedBox(width: 8),
              Text(vocal ? '原唱' : '伴奏'),
            ],
          ),
          color: vocal ? _gold : _cream),
      _divider,
      _button(
          '降调', Icons.remove, key > -6 ? () => playback.transposeBy(-1) : null),
      _action(
          '恢复原调',
          () => playback.setKey(0),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.music_note_outlined, size: 22),
              Text(key > 0 ? '+$key' : '$key'),
            ],
          )),
      _button('升调', Icons.add, key < 6 ? () => playback.transposeBy(1) : null),
    ]);
  }

  Widget _transport(PlaybackState state) {
    final hasSong = state.currentItem != null;
    final playing = hasSong && state.isPlaying;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _button('重唱', Icons.replay_rounded, hasSong ? playback.replay : null),
      const SizedBox(width: 26),
      IconButton.filled(
        tooltip: playing ? '暂停  Space' : '播放  Space',
        onPressed: hasSong ? playback.togglePlayPause : null,
        style: IconButton.styleFrom(
          backgroundColor: _cream,
          foregroundColor: const Color(0xff141314),
          fixedSize: const Size.square(68),
        ),
        iconSize: 36,
        icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
      ),
      const SizedBox(width: 26),
      _button('切歌', Icons.skip_next_rounded,
          () => playback.next(requestedByUser: true)),
    ]);
  }

  Widget _sound(int volume) {
    return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      _button(
          volume == 0 ? '取消静音' : '静音',
          volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
          playback.toggleMute),
      _button('减小音量', Icons.remove,
          volume > 0 ? () => playback.changeVolumeBy(-6) : null),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 58),
        child: Text('$volume%', textAlign: TextAlign.center),
      ),
      _button('增大音量', Icons.add,
          volume < 100 ? () => playback.changeVolumeBy(6) : null),
      const SizedBox(width: 20),
      _button('退出全屏  Esc', Icons.fullscreen_exit_rounded, preview.onExit),
    ]);
  }

  Widget _button(String hint, IconData icon, VoidCallback? onPressed) =>
      _action(hint, onPressed, Icon(icon));

  Widget _action(String hint, VoidCallback? onPressed, Widget child,
      {Color color = _cream}) {
    return Tooltip(
      message: hint,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: color,
          disabledForegroundColor: Colors.white38,
          minimumSize: const Size.square(54),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          iconSize: 30,
          textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          shape: const StadiumBorder(),
        ),
        child: child,
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.time});

  final ValueListenable<PreviewTimeValue> time;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: time,
        builder: (context, value, _) {
          final total = value.durationSeconds ?? 0;
          return DefaultTextStyle.merge(
            style: const TextStyle(
                fontSize: 16, fontFeatures: [FontFeature.tabularFigures()]),
            child: Row(children: [
              Text(value.elapsed),
              const SizedBox(width: 16),
              Expanded(
                  child: LinearProgressIndicator(
                value: total > 0
                    ? (value.elapsedSeconds / total).clamp(0.0, 1.0)
                    : 0,
                color: _gold,
                backgroundColor: Colors.white30,
                minHeight: 4,
                borderRadius: BorderRadius.circular(4),
                stopIndicatorRadius: 0,
                trackGap: 0,
              )),
              const SizedBox(width: 16),
              Text(value.total),
            ]),
          );
        },
      );
}
