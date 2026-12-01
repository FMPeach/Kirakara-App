import 'package:path/path.dart' as p;

import '../domain/external_song_source.dart';
import '../domain/media_asset.dart';
import '../domain/played_history_entry.dart';
import '../domain/song.dart';
import 'playback_asset_cache.dart';

/// Only queued/current history replays own this small, lazy media description.
/// Ordinary catalog and external songs retain their immutable Song behavior.
class HistoryReplaySong extends Song implements DeferredPlaybackSong {
  HistoryReplaySong({
    required Song display,
    required HistoryExternalPart part,
    required PlaybackAssetCache cache,
    required Future<Song> Function(ExternalSongSource) resolve,
    required String identity,
  })  : _part = part,
        _cache = cache,
        _resolve = resolve,
        _identity = identity,
        super(
          id: display.id,
          title: display.title,
          artist: display.artist,
          category: display.category,
          duration: display.duration,
          isExternal: true,
          externalSource: part.source,
          videoMasterClock: part.videoMasterClock,
          assets: List.unmodifiable(part.assets.map((hint) => MediaAsset(
                id: hint.id,
                type: hint.type,
                version: hint.version,
                uri: Uri.file(
                    p.join(cache.cacheDirectoryPath, hint.relativePath)),
              ))),
        );

  final HistoryExternalPart _part;
  final PlaybackAssetCache _cache;
  final Future<Song> Function(ExternalSongSource) _resolve;
  final String _identity;
  Song? _resolved;
  Future<void>? _preparing;
  bool _invalidated = false;
  int _revision = 0;
  int _resolution = 0;

  @override
  List<MediaAsset> get assets => _resolved?.assets ?? super.assets;
  @override
  bool get videoMasterClock =>
      _resolved?.videoMasterClock ?? super.videoMasterClock;
  @override
  Duration? get duration => _resolved?.duration ?? super.duration;
  @override
  ExternalSongSource? get externalSource =>
      _resolved?.externalSource ?? super.externalSource;
  @override
  String get downloadIdentity => '$_identity:$_revision';

  @override
  Future<void> preparePlayback() {
    final active = _preparing;
    if (active != null) return active;
    late final Future<void> task;
    task = _prepare().whenComplete(() {
      if (identical(_preparing, task)) _preparing = null;
    });
    _preparing = task;
    return task;
  }

  Future<void> _prepare() async {
    // File checks happen at admission, never on every UI update/history row.
    if (assets.every(_hasCompleteFile)) {
      if (_invalidated) _cache.resetFailuresForSong(this);
      _invalidated = false;
      return;
    }
    if (_resolved != null &&
        !_invalidated &&
        !_cache.hasMissingCompletedAsset(this)) {
      return;
    }

    final reusable = <MediaAsset>[];
    for (final asset in assets) {
      final active = _cache.activeAssetFor(asset);
      if (active != null) {
        reusable.add(active);
      } else if (_hasCompleteFile(asset)) {
        reusable.add(asset);
      }
    }
    if (!_invalidated && reusable.length == assets.length) {
      _resolved =
          _description(reusable, videoMasterClock, duration, externalSource);
      return;
    }

    final fresh = await _resolve(_part.source);
    if (!fresh.isExternal ||
        !fresh.assets.any((a) => a.type == MediaAssetType.video)) {
      throw StateError('外链解析未返回视频资源');
    }
    // A fresh resolution may pick another quality/codec. Use a separate cache
    // identity instead of appending its bytes to an old representation's .part.
    final generation = '$_identity-${++_resolution}';
    _resolved = _description(
      List.unmodifiable(fresh.assets
          .where((a) => a.type != MediaAssetType.cover)
          .map((a) => MediaAsset(
                id: '${a.id}-$generation',
                type: a.type,
                version: a.version,
                uri: a.uri,
                headers: a.headers,
              ))),
      fresh.videoMasterClock,
      fresh.duration,
      fresh.externalSource ?? _part.source,
    );
    _invalidated = false;
  }

  bool _hasCompleteFile(MediaAsset asset) {
    // The snapshot's expected length also protects a restored local descriptor.
    final hint = _part.assets.where((hint) => hint.id == asset.id).firstOrNull;
    return _cache.completedLocalPathFor(asset, minimumLength: hint?.length) !=
        null;
  }

  Song _description(List<MediaAsset> media, bool videoClock, Duration? length,
          ExternalSongSource? source) =>
      Song(
        id: id,
        title: title,
        artist: artist,
        category: category,
        duration: length,
        isExternal: true,
        externalSource: source,
        videoMasterClock: videoClock,
        assets: media,
      );

  @override
  void invalidatePreparation() {
    if (!_invalidated) _revision++;
    _invalidated = true;
  }
}
