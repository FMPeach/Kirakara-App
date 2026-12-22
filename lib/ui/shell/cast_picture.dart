import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../domain/media_asset.dart';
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
    required this.assets,
    required this.child,
  });

  final ValueListenable<bool> visible;
  final PlaybackService playback;
  final KirakaraShowService show;
  final Listenable assets;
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
    final cover = song?.assets
        .where((asset) => asset.type == MediaAssetType.cover)
        .firstOrNull;
    final label = switch ((song == null, state.isPlaying, show.isBuffering)) {
      (true, _, _) => '无线投屏',
      (_, false, _) => '已暂停',
      (_, _, true) => '正在缓冲',
      _ => '正在播放',
    };
    return Material(
      color: KiraColors.sidebar,
      child: Stack(fit: StackFit.expand, children: [
        if (cover != null)
          _AlbumBackdrop(key: ObjectKey(cover), cover: cover, assets: assets),
        Padding(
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
      ]),
    );
  }
}

/// Listen only until the optional cover lands. Other downloads and playback
/// ticks don't need to refresh the image.
class _AlbumBackdrop extends StatefulWidget {
  const _AlbumBackdrop({super.key, required this.cover, required this.assets});

  final MediaAsset cover;
  final Listenable assets;

  @override
  State<_AlbumBackdrop> createState() => _AlbumBackdropState();
}

class _AlbumBackdropState extends State<_AlbumBackdrop> {
  @override
  void initState() {
    super.initState();
    if (widget.cover.cachedPath?.isNotEmpty != true) {
      widget.assets.addListener(_coverReady);
    }
  }

  void _coverReady() {
    if (widget.cover.cachedPath?.isNotEmpty != true) return;
    widget.assets.removeListener(_coverReady);
    setState(() {});
  }

  @override
  void dispose() {
    widget.assets.removeListener(_coverReady);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.cover.cachedPath;
    if (path == null || path.isEmpty) return const SizedBox.shrink();
    // Share the controller's FileImage cache. Apply contrast only once a
    // frame is available, so failed or missing covers keep the plain card.
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
      frameBuilder: (_, image, frame, __) => frame == null
          ? const SizedBox.shrink()
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Color(0xDB0D0F14),
                    Color(0x990D0F14),
                    Color(0x600D0F14)
                  ],
                  stops: [0, 0.58, 1],
                ),
              ),
              child: image,
            ),
    );
  }
}
