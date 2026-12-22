import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../services/kirakara_show_service.dart';
import '../../services/playback_service.dart';
import '../theme/kirakara_theme.dart';

/// Android supplies the controls. Keep the navigator and its dialogs mounted
/// behind a static, scaled card while the TV owns the video.
class CastPicture extends StatelessWidget {
  const CastPicture({
    super.key,
    required this.visible,
    required this.playback,
    required this.show,
    required this.child,
  });

  final ValueListenable<bool> visible;
  final PlaybackService playback;
  final KirakaraShowService show;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: visible,
        child: child,
        builder: (context, compact, navigator) => Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: compact,
              child: TickerMode(enabled: !compact, child: navigator!),
            ),
            if (compact)
              ListenableBuilder(
                listenable: Listenable.merge([playback, show]),
                builder: (context, _) => _card(),
              ),
          ],
        ),
      );

  Widget _card() {
    final state = playback.state;
    final song = state.currentSong;
    final label = switch ((song == null, state.isPlaying, show.isBuffering)) {
      (true, _, _) => '无线投屏',
      (_, false, _) => '已暂停',
      (_, _, true) => '正在缓冲',
      _ => '正在播放',
    };
    return Material(
      color: KiraColors.sidebar,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 140),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(children: [
              const Icon(Icons.cast_connected,
                  size: 128, color: KiraColors.red),
              const SizedBox(width: 56),
              Text(label,
                  style: const TextStyle(
                      fontSize: 110, color: KiraColors.textSecondary)),
            ]),
            const SizedBox(height: 70),
            Text(song?.title ?? '等待点歌',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 190,
                    fontWeight: FontWeight.bold,
                    color: KiraColors.text)),
            const SizedBox(height: 22),
            Text(song?.artist?.name ?? 'Kirakara',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 122, color: KiraColors.textSecondary)),
          ],
        ),
      ),
    );
  }
}
