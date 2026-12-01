import 'artist.dart';
import 'external_song_source.dart';
import 'lyric_project.dart';
import 'media_asset.dart';

class Song {
  const Song({
    required this.id,
    required this.title,
    required this.category,
    required this.assets,
    this.artist,
    this.lyricProject,
    this.duration,
    this.code,
    this.tags = const [],
    this.coverColor = 0xffdd3e38,
    this.isExternal = false,
    this.videoMasterClock = false,
    this.externalSource,
  });

  final String id;
  final String title;
  final Artist? artist;
  final Duration? duration;
  final String category;
  final List<MediaAsset> assets;
  final LyricProject? lyricProject;
  final String? code;
  final List<String> tags;
  final int coverColor;
  final bool isExternal;
  final bool videoMasterClock;
  final ExternalSongSource? externalSource;

  /// 外部歌曲可包含独立视频/音频，但没有 KRL 和原唱/伴奏切换。
  bool get isExternalSong => isExternal;
}
