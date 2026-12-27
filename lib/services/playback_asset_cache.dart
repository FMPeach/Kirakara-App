import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../data/catalog/catalog_endpoint_selector.dart';
import '../domain/media_asset.dart';
import '../domain/external_song_source.dart';
import '../domain/song.dart';
import 'media_range.dart';
import 'media_stream_pump.dart';
import 'playback_media_io_worker.dart';
import 'video_range_batch.dart';
import 'windows_native_media_io.dart';

/// 播放周期缓存 — 下载歌曲媒体文件到本地临时目录。
///
/// 切歌或 App 退出时调用 [clear] 清理。
class PlaybackAssetCache extends ChangeNotifier {
  PlaybackAssetCache({
    required String baseUrl,
    CatalogEndpointSelector? endpointSelector,
    Directory? cacheDir,
    Directory? cacheRoot,
    http.Client? httpClient,
    http.Client? mediaHttpClient,
    Duration retryDelay = const Duration(milliseconds: 500),
    int maxAutomaticRetries = 3,
    int videoReadyBytes = 512 * 1024,
    bool enableNativeMediaIo = true,
    bool debugMediaIo = false,
  })  : assert(cacheDir == null || cacheRoot == null),
        assert(maxAutomaticRetries >= 0),
        assert(videoReadyBytes > 0),
        _baseUri = Uri.parse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/'),
        _endpointSelector = endpointSelector,
        _cacheDir = cacheDir ?? _createSessionCacheDirectory(cacheRoot),
        _http = httpClient ?? http.Client(),
        _mediaHttp = mediaHttpClient ?? http.Client(),
        _retryDelay = retryDelay,
        _maxAutomaticRetries = maxAutomaticRetries,
        _videoReadyBytes = videoReadyBytes {
    if (httpClient == null && mediaHttpClient == null) {
      _mediaIoWorker = PlaybackMediaIoWorker(
        onServerMetrics: _ioMetrics.addWorkerServerMetrics,
        reserveProxy: _reserveProxy,
      );
      if (Platform.isWindows && enableNativeMediaIo) {
        _nativeMediaIo = WindowsNativeMediaIo(debugLogging: debugMediaIo);
      }
    }
  }

  static Directory _createSessionCacheDirectory(Directory? cacheRoot) {
    final root = cacheRoot ??
        Directory(p.join(Directory.systemTemp.path, 'Kirakara_Cache'));
    final directory = Directory(
      p.join(root.path, 'session_$pid'),
    );
    // A PID can be reused after an abnormal exit. The Windows runner also
    // removes abandoned session directories, but clearing our own path here
    // keeps this constructor safe on every platform.
    if (directory.existsSync()) {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // If another resource is still releasing, creation below can reuse the
        // directory and the runner will perform the final cleanup on exit.
      }
    }
    directory.createSync(recursive: true);
    _writeSessionMarker(directory);
    return directory;
  }

  static void _writeSessionMarker(Directory directory) {
    try {
      File(
        p.join(
          Directory.systemTemp.path,
          'kirakara_cache_session_$pid.path',
        ),
      ).writeAsStringSync(directory.absolute.path, flush: true);
    } on FileSystemException {
      // Dart cleanup still runs; the Windows runner marker is an extra guard.
    }
  }

  static void _deleteSessionMarker() {
    try {
      final marker = File(
        p.join(
          Directory.systemTemp.path,
          'kirakara_cache_session_$pid.path',
        ),
      );
      if (marker.existsSync()) marker.deleteSync();
    } on FileSystemException {
      // The native runner also removes the marker after engine shutdown.
    }
  }

  final Uri _baseUri;
  final CatalogEndpointSelector? _endpointSelector;
  final Directory _cacheDir;
  final http.Client _http;
  final http.Client _mediaHttp;
  final Duration _retryDelay;
  final int _maxAutomaticRetries;
  final int _videoReadyBytes;
  final Map<String, Future<void>> _downloads = {};
  final Map<String, MediaAsset> _activeAssets = {};
  final Map<String, MediaAsset> _streamAssets = {};
  final Map<String, _DownloadState> _downloadStates = {};
  final Map<String, int> _songPriorities = {};
  final Map<String, _VideoWindow> _videos = {};
  String? _bufferingSongId;
  final _AsyncPreemptivePermitPool _downloadConnectionPool =
      _AsyncPreemptivePermitPool(25);
  final _PlaybackAssetIoMetrics _ioMetrics = _PlaybackAssetIoMetrics();
  PlaybackMediaIoWorker? _mediaIoWorker;
  WindowsNativeMediaIo? _nativeMediaIo;
  int? _workerStreamPort;
  Future<int>? _workerStreamServerFuture;
  HttpServer? _streamServer;
  Future<HttpServer>? _streamServerFuture;
  bool _disposed = false;

  String get cacheDirectoryPath => _cacheDir.path;

  String cachePathForAsset(MediaAsset asset) => _localPathFor(asset);

  int? cachedLengthHint(MediaAsset asset) =>
      _downloadStates[_localPathFor(asset)]?.totalLength;

  MediaAsset? activeAssetFor(MediaAsset asset) =>
      _activeAssets[_localPathFor(asset)];

  bool hasMissingCompletedAsset(Song song) => song.assets.any((asset) =>
      _downloadStates[_localPathFor(asset)]?.complete == true &&
      completedLocalPathFor(asset) == null);

  /// Used on an explicit replay/preparation, never while painting history.
  String? completedLocalPathFor(MediaAsset asset, {int? minimumLength}) {
    final path = existingLocalPathFor(asset) ?? _completedPartFor(asset)?.path;
    if (path == null) return null;
    try {
      final length = File(path).lengthSync();
      final expected = cachedLengthHint(asset);
      if (length <= 0 ||
          (expected != null && length < expected) ||
          (minimumLength != null && length < minimumLength)) {
        return null;
      }
      asset.cachedPath = path;
      return path;
    } on FileSystemException {
      return null;
    }
  }

  // Catalog songs do not always include a duration. Use the actual runtime
  // once the existing player has opened the item, independent of HUD settings.
  void noteVideoDuration(Song song, Duration? duration) {
    if (duration == null || duration <= Duration.zero) return;
    for (final asset in song.assets) {
      if (asset.type == MediaAssetType.video && !asset.uri.isScheme('file')) {
        _downloadStateFor(asset).videoDuration = duration;
      }
    }
  }

  // Android's growing file bypasses the loopback HTTP reader. This is only
  // a scheduling hint; playback remains governed by the native clock.
  void noteVideoBuffering(String? songId) {
    _bufferingSongId = songId;
  }

  Future<void> _withPreparedSong(Song song, Future<void> Function() action) {
    if (song is! DeferredPlaybackSong) {
      noteVideoDuration(song, song.duration);
      return action();
    }
    return () async {
      final deferred = song as DeferredPlaybackSong;
      try {
        await deferred.preparePlayback();
        if (_disposed) return;
        noteVideoDuration(song, song.duration);
        // Complete local replays still use the established HTTP bridge.
        for (final asset in song.assets) {
          if (!asset.uri.isScheme('file')) continue;
          final local = completedLocalPathFor(asset);
          if (local != null) {
            // The completed file may still carry its progressive .part name.
            final state = _downloadStateFor(asset);
            state.totalLength = await File(local).length();
            state.downloadedBytes = state.totalLength!;
            state.persistedBytes = state.totalLength!;
            state.complete = true;
            state.resetFailure();
            state.markAvailable();
            if (asset.type == MediaAssetType.video && !_disposed) {
              await _ensureStreamServer();
              if (_disposed) return;
              await _prepareStreamAsset(asset);
            }
          }
        }
        if (!_disposed) await action();
      } catch (_) {
        deferred.invalidatePreparation();
        rethrow;
      }
    }();
  }

  /// Current-process counters for diagnosing media I/O overhead.
  ///
  /// The snapshot is never persisted and contains no URLs, cookies, headers,
  /// account data, or file names. Reading it does not notify listeners.
  PlaybackAssetIoDiagnostics get ioDiagnostics => _ioMetrics.snapshot();

  /// Emits one explicitly requested diagnostics sample in debug builds.
  void debugLogIoDiagnostics() {
    assert(() {
      debugPrint('[playback-io] $ioDiagnostics');
      return true;
    }());
  }

  Future<int> cacheSizeBytes() async {
    if (!await _cacheDir.exists()) return 0;
    var total = 0;
    await for (final entity in _cacheDir.list(recursive: true)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } on FileSystemException {
          // A progressive file may be moving from .part while we inspect it.
        }
      }
    }
    return total;
  }

  /// 确保歌曲全部 assets 完整下载。完成后回填 [MediaAsset.cachedPath] 和
  /// [song.lyricProject.cachedPath]。
  Future<void> ensureSongAssets(Song song) =>
      _withPreparedSong(song, () => _ensureSongAssets(song));

  Future<void> _ensureSongAssets(Song song) async {
    _songPriorities.putIfAbsent(song.id, () => 0);
    await Future.wait(
      song.assets
          .where(_isPlaybackAsset)
          .map((asset) => _ensureOne(song.id, asset)),
    );
    for (final cover in song.assets.where(_isOptionalAsset)) {
      _startBackgroundDownload(song.id, cover, required: false);
    }
    _syncLyricProject(song);
  }

  /// 播放前准备：KRL 等小资源和音频完整缓存；视频同时启动后台渐进缓存。
  ///
  /// 当前 Show 音频链路仍需要先拿到完整音频再解码，因此 vocal/inst 仍然
  /// 会被等待。视频只有在尚未完整落盘时才注册本机渐进缓存入口。
  Future<void> ensurePlaybackAssets(Song song, {bool awaitAudio = true}) =>
      _withPreparedSong(
          song, () => _ensurePlaybackAssets(song, awaitAudio: awaitAudio));

  Future<void> _ensurePlaybackAssets(
    Song song, {
    bool awaitAudio = true,
  }) async {
    _songPriorities.putIfAbsent(song.id, () => 0);
    final blocking = <Future<void>>[];
    final videos = <MediaAsset>[];
    for (final asset in song.assets) {
      if (_isOptionalAsset(asset)) {
        _startBackgroundDownload(song.id, asset, required: false);
        continue;
      }
      if (!_isPlaybackAsset(asset)) continue;
      if (asset.type == MediaAssetType.video) {
        videos.add(asset);
        final availability = _downloadStateFor(asset).whenAvailable;
        _startBackgroundDownload(song.id, asset, background: true);
        blocking.add(availability);
      } else if (_isAudio(asset.type)) {
        final task = _ensureOne(song.id, asset);
        if (awaitAudio) {
          blocking.add(task);
        } else {
          unawaited(task);
        }
      } else {
        blocking.add(_ensureOne(song.id, asset));
      }
    }
    final streamVideos = videos
        .where((asset) => existingLocalPathFor(asset) == null)
        .toList(growable: false);
    if (streamVideos.isNotEmpty) {
      await _ensureStreamServer();
      await Future.wait(streamVideos.map(_prepareStreamAsset));
    }
    await Future.wait(blocking);
    _syncLyricProject(song);
  }

  /// 队列预热用：歌词、原唱、伴奏和视频都并发启动下载，调用方不等待。
  ///
  /// 这个方法不等待音频完成，专门给“队列里后续歌曲”提前占坑。播放真正
  /// 落到这首歌时，[ensurePlaybackAssets] 会复用同一个下载任务并等待
  /// 音频/KRL 等必要资源完整落盘。
  void prefetchPlaybackAssets(Song song) {
    unawaited(cacheQueuedSong(song).catchError((Object _) {}));
  }

  /// 完整缓存必需资源后结束。供滚动下载调度使用，封面单独在后台处理。
  /// 视频的起播阈值只影响播放准备，不会提前完成这个 Future。
  Future<void> cacheQueuedSong(Song song) =>
      _withPreparedSong(song, () => _cacheQueuedSong(song));

  Future<void> _cacheQueuedSong(Song song) async {
    _songPriorities.putIfAbsent(song.id, () => 2);
    final videos = <MediaAsset>[];
    final downloads = <Future<void>>[];
    for (final asset in song.assets) {
      if (_isOptionalAsset(asset)) {
        _startBackgroundDownload(song.id, asset,
            background: true, required: false);
        continue;
      }
      if (!_isPlaybackAsset(asset)) continue;
      if (asset.type == MediaAssetType.video) {
        videos.add(asset);
      }
      downloads.add(_ensureOne(
        song.id,
        asset,
        background: true,
      ));
    }
    final streamVideos = videos
        .where((asset) => existingLocalPathFor(asset) == null)
        .toList(growable: false);
    if (streamVideos.isNotEmpty) {
      downloads.add(_ensureStreamServer().then((_) async {
        await Future.wait(streamVideos.map(_prepareStreamAsset));
      }));
    }
    await Future.wait(downloads);
    _syncLyricProject(song);
  }

  /// 队列预热用：所有资源并发启动下载，调用方不等待。
  void prefetchSongAssets(Song song) {
    prefetchPlaybackAssets(song);
  }

  /// 设置歌曲下载优先级：0=当前播放，1=standby，数值越大越靠后。
  ///
  /// 所有歌曲共用连接池。阻塞播放的回源优先，封面最后。
  /// 被抢占资源保留 `.part` 并稍后 Range 续传。
  void setSongPriority(String songId, int priority) {
    final normalized = priority < 0 ? 0 : priority;
    if (_songPriorities[songId] == normalized) return;
    _songPriorities[songId] = normalized;
    for (final video in _videos.values) {
      if (video.songId == songId && !video.eligible) video.revoke();
    }
    _downloadConnectionPool.prioritiesChanged();
  }

  void validateRequiredPlaybackAssets(Song song) {
    final availableTypes = song.assets.map((asset) => asset.type).toSet();
    final requiredTypes = song.isExternal
        ? const [MediaAssetType.video]
        : const [
            MediaAssetType.video,
            MediaAssetType.vocal,
            MediaAssetType.accompaniment,
            MediaAssetType.lyric,
          ];
    final missing = requiredTypes
        .where((type) => !availableTypes.contains(type))
        .map(_assetTypeLabel)
        .toList(growable: false);
    if (missing.isEmpty) return;
    throw PlaybackAssetDownloadException(
      songId: song.id,
      message: '缺少播放必需资源：${missing.join('、')}',
    );
  }

  void resetFailuresForSong(Song song) {
    for (final asset in song.assets) {
      _downloadStateFor(asset).resetFailure();
    }
    _notifyProgressListeners();
  }

  /// 歌曲所有已知 asset 是否已完整缓存。
  bool isSongFullyCached(Song song) {
    final playbackAssets = song.assets.where(_isPlaybackAsset).toList();
    if (playbackAssets.isEmpty) return true;
    for (final asset in playbackAssets) {
      final local = existingLocalPathFor(asset);
      if (local == null) return false;
    }
    // 没有正在进行的下载
    final inProgress = _downloads.keys.any(
      (key) => playbackAssets.any((asset) => key.startsWith('${asset.id}|')),
    );
    return !inProgress;
  }

  /// 歌曲级聚合下载进度。
  ({int total, int downloaded, bool complete}) songProgress(Song song) {
    var total = 0;
    var downloaded = 0;
    var complete = true;
    for (final asset in song.assets.where(_isPlaybackAsset)) {
      final p = _progressForAsset(asset);
      if (p.totalBytes != null) total += p.totalBytes!;
      downloaded += p.downloadedBytes;
      if (!p.isComplete) complete = false;
    }
    return (total: total, downloaded: downloaded, complete: complete);
  }

  /// 播放时优先返回完整缓存/本地文件；没有完整缓存时返回可流式读取的 HTTP URL。
  /// 视频统一走本地流服务器（即使已完整缓存），避免 MF 引擎直接读文件时
  /// 的文件系统瓶颈和缓冲不足问题。
  String? playbackPathFor(MediaAsset asset) {
    if (asset.type == MediaAssetType.video) {
      if (Platform.isAndroid) {
        final file = existingLocalPathFor(asset);
        if (file != null) return file;
      }
      final streamUrl = _localStreamUrlFor(asset);
      if (streamUrl != null) return streamUrl;
      return _remoteUrlFor(asset);
    }
    final local = existingLocalPathFor(asset);
    if (local != null) return local;
    return _remoteUrlFor(asset);
  }

  /// 只返回已经完整存在的本地文件。音频和 KRL 当前需要走这里。
  String? existingLocalPathFor(MediaAsset asset) {
    final cached = asset.cachedPath;
    if (cached != null && cached.isNotEmpty && File(cached).existsSync()) {
      return cached;
    }
    if (asset.uri.isScheme('file')) {
      final path = asset.uri.toFilePath(windows: Platform.isWindows);
      return File(path).existsSync() ? path : null;
    }
    final local = _localPathFor(asset);
    if (File(local).existsSync()) {
      asset.cachedPath = local;
      return local;
    }
    return null;
  }

  /// Only sample an active wait. Unlike queue progress, this never stats files
  /// or includes another song, a cover, or an already completed .part.
  BufferingDownload? bufferingDownload(Song song, {required bool preparing}) {
    var pending = false;
    var waitingForBytes = false;
    var rate = 0.0;
    final now = DateTime.now();
    for (final asset in song.assets) {
      final video = asset.type == MediaAssetType.video;
      if ((!preparing && !video) ||
          !_isPlaybackAsset(asset) ||
          asset.uri.isScheme('file')) {
        continue;
      }
      final path = _localPathFor(asset);
      final state = _downloadStates[path];
      if (state == null || state.failed || state.complete) continue;
      if (!_activeAssets.containsKey(path) &&
          !(preparing && !state.available)) {
        continue;
      }
      pending = true;
      // Android reads the growing file directly. On desktop a decoder can
      // miss deadlines even while the HTTP reader has plenty of data.
      if (video &&
          (Platform.isAndroid ||
              (_mediaIoWorker?.waitingForBytes(path) ?? true))) {
        waitingForBytes = true;
      }
      final sample = state._lastSampleAt;
      if (sample != null &&
          now.difference(sample) < const Duration(seconds: 1)) {
        rate += state.bytesPerSecond;
      }
    }
    return pending
        ? (bytesPerSecond: rate.round(), waitingForBytes: waitingForBytes)
        : null;
  }

  PlaybackAssetProgress progressForSong(Song song) {
    var totalBytes = 0;
    var downloadedBytes = 0;
    var knownAssets = 0;
    var completeAssets = 0;
    var failedAssets = 0;
    var bytesPerSecond = 0.0;
    String? errorMessage;

    final assets = song.assets.where(_isPlaybackAsset).toList(growable: false);
    for (final asset in assets) {
      final progress = _progressForAsset(asset);
      if (progress.totalBytes != null && progress.totalBytes! > 0) {
        totalBytes += progress.totalBytes!;
        knownAssets++;
      }
      downloadedBytes += progress.downloadedBytes;
      bytesPerSecond += progress.bytesPerSecond;
      if (progress.isComplete) completeAssets++;
      // A history descriptor can point at a file that was evicted while queued.
      // Its normal admission refreshes the source; this is not a download error.
      if (progress.isFailed &&
          !(song is DeferredPlaybackSong && asset.uri.isScheme('file'))) {
        failedAssets++;
        errorMessage ??= progress.errorMessage;
      }
    }

    return PlaybackAssetProgress(
      totalBytes: totalBytes,
      downloadedBytes: totalBytes > 0
          ? downloadedBytes.clamp(0, totalBytes).toInt()
          : downloadedBytes,
      bytesPerSecond: bytesPerSecond,
      knownAssets: knownAssets,
      completeAssets: completeAssets,
      assetCount: assets.length,
      failedAssets: failedAssets,
      errorMessage: errorMessage,
    );
  }

  void _syncLyricProject(Song song) {
    final lp = song.lyricProject;
    if (lp != null) {
      for (final a in song.assets) {
        if (a.type == MediaAssetType.lyric && a.cachedPath != null) {
          lp.cachedPath = a.cachedPath;
          break;
        }
      }
    }
  }

  Future<void> _ensureOne(
    String songId,
    MediaAsset asset, {
    bool background = false,
    bool required = true,
  }) {
    final state = _downloadStateFor(asset);
    final previousError = state.error;
    if (previousError != null) return Future<void>.error(previousError);

    // 已有有效本地文件，跳过
    if (asset.cachedPath != null && asset.cachedPath!.isNotEmpty) {
      final f = File(asset.cachedPath!);
      if (f.existsSync()) {
        state.markAvailable();
        return Future.value();
      }
    }

    // A completed progressive video can remain as `.part` while Media
    // Foundation still has the file open. Treat it as a finished cache entry
    // and retry the cosmetic rename without issuing another HTTP request.
    final completedPart = _completedPartFor(asset);
    if (completedPart != null) {
      return _promoteCompletedPart(asset, completedPart);
    }

    // 本地 file:// 无需下载
    if (asset.uri.isScheme('file')) {
      final path = asset.uri.toFilePath(windows: Platform.isWindows);
      if (File(path).existsSync()) {
        asset.cachedPath = path;
        state.markAvailable();
        return Future.value();
      }
      return _failWithoutDownload(
        state,
        PlaybackAssetDownloadException(
          songId: songId,
          assetType: asset.type,
          message: '本地播放资源不存在：$path',
        ),
      );
    }

    return _ensureRemoteOne(
      songId: songId,
      asset: asset,
      state: state,
      background: background,
      required: required,
    );
  }

  Future<void> _ensureRemoteOne({
    required String songId,
    required MediaAsset asset,
    required _DownloadState state,
    required bool background,
    required bool required,
  }) async {
    String? url;
    try {
      url = await _resolvedRemoteUrlFor(asset);
    } on Object catch (error) {
      return _failWithoutDownload(
        state,
        PlaybackAssetDownloadException(
          songId: songId,
          assetType: asset.type,
          message: '曲库服务器不可用：$error',
        ),
      );
    }
    if (url == null) {
      return _failWithoutDownload(
        state,
        PlaybackAssetDownloadException(
          songId: songId,
          assetType: asset.type,
          message: '播放资源地址无效',
        ),
      );
    }

    final localPath = _localPathFor(asset);
    // Signed URLs may change while the same cache file is already open.
    final key = localPath;
    final active = _downloads[key];
    if (active != null) {
      await active;
      await _hydrateCachedAsset(asset, localPath);
      return;
    }

    late final Future<void> future;
    _activeAssets[localPath] = asset;
    if (asset.type == MediaAssetType.video) {
      _videos[localPath] = _VideoWindow(this, songId, localPath, state);
    }
    future = _ensureOneDownload(
      songId: songId,
      url: url,
      localPath: localPath,
      asset: asset,
      client: background ? _mediaHttp : _http,
      required: required,
    ).whenComplete(() {
      if (identical(_downloads[key], future)) {
        _downloads.remove(key);
      }
      if (identical(_activeAssets[localPath], asset)) {
        _activeAssets.remove(localPath);
        _videos.remove(localPath)?.detach();
      }
    });
    _downloads[key] = future;
    await future;
  }

  Future<VoidCallback?> _reserveProxy(
      String localPath, Future<void> disconnected) async {
    final lease = await _downloadConnectionPool.acquire(
      videoPath: localPath,
      priority: () => 0,
      cancel: disconnected,
    );
    if (lease.preemptRequested) {
      lease.release();
      return null;
    }
    _ioMetrics.connectionOpened();
    return () {
      _ioMetrics.connectionClosed();
      lease.release();
    };
  }

  int _basePriority(String songId, MediaAsset asset) {
    if (_isOptionalAsset(asset)) return 10;
    final rank = _songPriorities[songId] ?? 2;
    if (rank == 0) return asset.type == MediaAssetType.video ? 0 : 1;
    if (rank == 1) {
      if (asset.type == MediaAssetType.video ||
          !_videos.values.any((v) => v.songId == songId)) {
        return 2;
      }
      return 4;
    }
    return 4 + rank;
  }

  Future<void> _ensureOneDownload({
    required String songId,
    required String url,
    required String localPath,
    required MediaAsset asset,
    required http.Client client,
    required bool required,
  }) async {
    if (await _hydrateCachedAsset(asset, localPath)) return;

    var retries = 0;
    while (!_disposed) {
      var retryAfterFailure = false;
      final connectionLease = await _downloadConnectionPool.acquire(
        videoPath: asset.type == MediaAssetType.video ? localPath : null,
        priority: () => _basePriority(songId, asset),
      );
      if (connectionLease.preemptRequested) {
        connectionLease.release();
        continue;
      }
      _ioMetrics.connectionOpened();
      try {
        if (_disposed) return;
        if (await _hydrateCachedAsset(asset, localPath)) return;
        _downloadStateFor(asset).lastError = null;
        final result = await _downloadToCache(
          url,
          localPath,
          asset,
          client: client,
          connectionLease: connectionLease,
        );
        if (result == _DownloadAttemptResult.finished) return;
        if (result == _DownloadAttemptResult.failed ||
            result == _DownloadAttemptResult.sourceChanged) {
          retryAfterFailure = true;
          final state = _downloadStateFor(asset);
          if (result == _DownloadAttemptResult.sourceChanged) {
            await _discardStalePrefix(localPath, state);
          }
          final error = state.lastError ??
              PlaybackAssetDownloadException(
                songId: songId,
                assetType: asset.type,
                message: '下载失败',
              );
          if (retries >= (required ? _maxAutomaticRetries : 0)) {
            state.markFailed(error);
            _notifyProgressListeners();
            throw error;
          }
          retries++;
        }
      } finally {
        _ioMetrics.connectionClosed();
        connectionLease.release();
      }
      if (retryAfterFailure) {
        await Future<void>.delayed(_retryDelay);
      } else {
        // Preemption does not consume a retry. Preserve `.part` and re-enter
        // the priority queue immediately for an HTTP Range continuation.
        await Future<void>.delayed(Duration.zero);
      }
    }
  }

  Future<void> _discardStalePrefix(String path, _DownloadState state) async {
    // Only the owner of this session's .part reaches here, after its writer
    // has stopped. Never truncate an inode still being read by a decoder.
    final part = File('$path.part');
    try {
      if (await part.exists()) await part.delete();
    } on FileSystemException {
      // Open Windows handles may delay removal. Keep the old validator so
      // a retry still cannot append bytes from another representation.
      return;
    }
    _mediaIoWorker?.invalidatePartial(path);
    _videos[path]?._disabled = true;
    state
      ..etag = null
      ..totalLength = null
      ..available = false
      ..persistedBytes = 0
      ..downloadedBytes = 0
      .._lastSampleAt = null
      ..bytesPerSecond = 0;
    if (state._availability?.isCompleted ?? false) state._availability = null;
  }

  void _startBackgroundDownload(
    String songId,
    MediaAsset asset, {
    bool background = false,
    bool required = true,
  }) {
    unawaited(
      _ensureOne(
        songId,
        asset,
        background: background,
        required: required,
      ).catchError((Object _) {}),
    );
  }

  Future<void> _failWithoutDownload(
    _DownloadState state,
    PlaybackAssetDownloadException error,
  ) {
    state.markFailed(error);
    _notifyProgressListeners();
    return Future<void>.error(error);
  }

  Future<bool> _hydrateCachedAsset(
    MediaAsset asset,
    String localPath,
  ) async {
    final localFile = File(localPath);
    if (!await localFile.exists()) return false;
    asset.cachedPath = localPath;
    final state = _downloadStateFor(asset);
    state.totalLength = await localFile.length();
    state.downloadedBytes = state.totalLength ?? 0;
    state.persistedBytes = state.downloadedBytes;
    state.complete = true;
    state.markAvailable();
    return true;
  }

  String? _remoteUrlFor(MediaAsset asset) {
    if (asset.uri.isScheme('http') || asset.uri.isScheme('https')) {
      return asset.uri.toString();
    }
    if (asset.uri.hasScheme) return null;
    final baseUrl = _endpointSelector?.activeBaseUrl ?? _baseUri;
    return baseUrl.resolveUri(asset.uri).toString();
  }

  Future<String?> _resolvedRemoteUrlFor(MediaAsset asset) async {
    if (!asset.uri.hasScheme) {
      await _endpointSelector?.resolve();
    }
    return _remoteUrlFor(asset);
  }

  String _localPathFor(MediaAsset asset) {
    var ext = p.extension(asset.uri.path);
    if (ext.isEmpty) ext = '.bin';
    if ((Platform.isMacOS || Platform.isIOS) && ext.toLowerCase() == '.m4s') {
      ext = _isAudio(asset.type) ? '.m4a' : '.mp4';
    }
    final safeId = asset.id.replaceAll(RegExp(r'[^a-zA-Z0-9_.-]+'), '_');
    return p.join(
      _cacheDir.path,
      '${safeId}_${asset.type.name}_v${asset.version}$ext',
    );
  }

  Future<_DownloadAttemptResult> _downloadToCache(
    String url,
    String localPath,
    MediaAsset asset, {
    required http.Client client,
    required _PreemptiblePermitLease connectionLease,
  }) async {
    final native = _nativeMediaIo;
    if (native != null) {
      // Windows production downloads are native-only. The Dart worker still
      // owns the loopback progressive server, but it must not silently replace
      // a failed WinHTTP transfer and reintroduce high-cost media I/O.
      if (!await native.isAvailable()) {
        _downloadStateFor(asset).lastError = PlaybackAssetDownloadException(
          assetType: asset.type,
          message: 'Windows 原生媒体下载不可用',
        );
        return _DownloadAttemptResult.failed;
      }
      return _downloadToCacheNative(
        native: native,
        url: url,
        localPath: localPath,
        asset: asset,
        connectionLease: connectionLease,
      );
    }
    final worker = _mediaIoWorker;
    if (worker != null) {
      return _downloadToCacheInWorker(
        worker: worker,
        url: url,
        localPath: localPath,
        asset: asset,
        connectionLease: connectionLease,
      );
    }
    try {
      if (connectionLease.preemptRequested) {
        return _DownloadAttemptResult.preempted;
      }
      final localFile = File(localPath);
      final partFile = File('$localPath.part');
      final state = _downloadStateFor(asset);
      await localFile.parent.create(recursive: true);

      var existingBytes = await partFile.exists() ? await partFile.length() : 0;
      final request = http.Request('GET', Uri.parse(url));
      request.headers.addAll(asset.headers);
      request.headers[HttpHeaders.acceptEncodingHeader] = 'identity';
      if (existingBytes > 0) {
        if (state.etag != null) {
          request.headers[HttpHeaders.ifRangeHeader] = state.etag!;
        }
        request.headers[HttpHeaders.rangeHeader] = 'bytes=$existingBytes-';
      }

      final response = await client.send(request);
      if (connectionLease.preemptRequested) {
        await response.stream.listen((_) {}).cancel();
        return _DownloadAttemptResult.preempted;
      }
      if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
        await response.stream.drain<void>();
        if (confirmedMediaEnd(response, existingBytes, state.etag)) {
          state.complete = true;
          state.totalLength = existingBytes;
          state.downloadedBytes = state.totalLength ?? 0;
          state.persistedBytes = state.downloadedBytes;
          state.markAvailable();
          _notifyProgressListeners();
          await _promoteCompletedPart(asset, partFile);
          return _DownloadAttemptResult.finished;
        }
        state.lastError = PlaybackAssetDownloadException(
          assetType: asset.type,
          statusCode: response.statusCode,
          message: '无法确认续传文件完整性',
        );
        return _DownloadAttemptResult.failed;
      }
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.partialContent) {
        await response.stream.drain<void>();
        state.lastError = PlaybackAssetDownloadException(
          assetType: asset.type,
          statusCode: response.statusCode,
          message: '服务器返回 HTTP ${response.statusCode}',
        );
        return _DownloadAttemptResult.failed;
      }

      final tag = strongMediaTag(response.headers[HttpHeaders.etagHeader]);
      if (!mediaIdentityEncoding(response) ||
          (response.statusCode == HttpStatus.partialContent &&
              mediaRangeLength(response, existingBytes) == null) ||
          (existingBytes > 0 && state.etag != null && tag != state.etag)) {
        await response.stream.listen((_) {}).cancel();
        if (existingBytes > 0 && state.etag != null && tag != state.etag) {
          return _DownloadAttemptResult.sourceChanged;
        }
        throw const FormatException('续传范围或资源版本不匹配');
      }
      state.etag = tag;
      state.lastError = null;
      final append =
          response.statusCode == HttpStatus.partialContent && existingBytes > 0;
      if (!append) {
        existingBytes = 0;
      }

      state.totalLength = _expectedLength(response, existingBytes);
      state.downloadedBytes = existingBytes;
      state.persistedBytes = existingBytes;
      state.complete = false;
      state.markSample(existingBytes);
      if (existingBytes >= _readyThresholdFor(asset, state.totalLength)) {
        state.markAvailable();
      }
      _notifyProgressListeners();

      final writer = await partFile.open(
        mode: append ? FileMode.append : FileMode.write,
      );
      late final MediaStreamPumpResult pumpResult;
      try {
        final pump = MediaStreamPump(
          stream: response.stream,
          writer: writer,
          onReceived: (length) {
            _ioMetrics.receivedChunk(length);
            state.downloadedBytes += length;
          },
          onPersisted: (length) {
            _ioMetrics.writeCompleted(length);
            state.persistedBytes += length;
            state.markSample(state.persistedBytes);
            if (!state.available &&
                state.persistedBytes >=
                    _readyThresholdFor(asset, state.totalLength)) {
              state.markAvailable();
            }
            _notifyProgressListeners();
          },
          onBufferedBytesChanged: _ioMetrics.bufferedBytesChanged,
        );
        _ioMetrics.preemptionHandlerRegistered();
        connectionLease.setPreemptHandler(() {
          _ioMetrics.preemptionRequested();
          pump.cancel();
        });
        if (connectionLease.preemptRequested) pump.cancel();
        pumpResult = await pump.run();
        connectionLease.clearPreemptHandler();
      } finally {
        connectionLease.clearPreemptHandler();
        await writer.close();
      }
      if (pumpResult == MediaStreamPumpResult.cancelled) {
        return _DownloadAttemptResult.preempted;
      }

      final expectedLength = _expectedLength(response, existingBytes);
      final actualLength = await partFile.length();
      if (expectedLength == null || actualLength == expectedLength) {
        // Completion is defined by bytes on disk, not by whether Windows lets
        // us rename a file that MF is currently reading. Mark it complete
        // first so the queue cannot get stuck at 100% or download it twice.
        state.complete = true;
        state.totalLength = actualLength;
        state.downloadedBytes = actualLength;
        state.persistedBytes = actualLength;
        state.markAvailable();
        state.markSample(actualLength);
        _notifyProgressListeners();
        await _promoteCompletedPart(asset, partFile);
        return _DownloadAttemptResult.finished;
      }
      state.lastError = PlaybackAssetDownloadException(
        assetType: asset.type,
        message: '下载提前结束：$actualLength/$expectedLength bytes',
      );
      return _DownloadAttemptResult.failed;
    } catch (error) {
      _downloadStateFor(asset).lastError = PlaybackAssetDownloadException(
        assetType: asset.type,
        message: '下载连接失败：$error',
      );
      return connectionLease.preemptRequested
          ? _DownloadAttemptResult.preempted
          : _DownloadAttemptResult.failed;
    }
  }

  Future<_DownloadAttemptResult> _downloadToCacheNative({
    required WindowsNativeMediaIo native,
    required String url,
    required String localPath,
    required MediaAsset asset,
    required _PreemptiblePermitLease connectionLease,
  }) async {
    final state = _downloadStateFor(asset);
    if (connectionLease.preemptRequested) {
      return _DownloadAttemptResult.preempted;
    }
    final window = _videos[localPath];
    final operation = await native.startDownload(
      url: url,
      localPath: localPath,
      headers: asset.headers,
      previousTag: state.etag,
      readyBytes: _videoReadyBytes,
      isVideo: asset.type == MediaAssetType.video,
      onProgress: (progress) {
        _applyIoProgress(state, progress);
        window?.sample(progress);
        if (asset.type == MediaAssetType.video) {
          _mediaIoWorker?.updateStreamAssetState(
            localPath: localPath,
            totalLength: progress.totalLength,
            persistedBytes: progress.persistedBytes,
            producerActive: true,
          );
        }
      },
    );
    if (operation == null) {
      state.lastError = PlaybackAssetDownloadException(
        assetType: asset.type,
        message: 'Windows 原生媒体下载启动失败',
      );
      return _DownloadAttemptResult.failed;
    }
    window?.transfer = operation;
    _mediaIoWorker?.updateStreamAssetState(
      localPath: localPath,
      totalLength: state.totalLength,
      persistedBytes: state.persistedBytes,
      producerActive: true,
    );
    try {
      _ioMetrics.preemptionHandlerRegistered();
      connectionLease.setPreemptHandler(() {
        _ioMetrics.preemptionRequested();
        operation.cancel();
      });
      if (connectionLease.preemptRequested) operation.cancel();
      final result = await operation.result;
      _ioMetrics.addWorkerDownloadResult(result);
      if (result.status == MediaIoWorkerAttemptStatus.failed) {
        _debugLogNativeMediaFailure(url, result);
      }
      return _applyIoResult(
        result: result,
        state: state,
        localPath: localPath,
        asset: asset,
      );
    } catch (error) {
      if (connectionLease.preemptRequested) {
        return _DownloadAttemptResult.preempted;
      }
      state.lastError = PlaybackAssetDownloadException(
        assetType: asset.type,
        message: 'Windows 原生下载连接失败：$error',
      );
      return _DownloadAttemptResult.failed;
    } finally {
      connectionLease.clearPreemptHandler();
      window?.detach();
      _mediaIoWorker?.updateStreamAssetState(
        localPath: localPath,
        totalLength: state.totalLength,
        persistedBytes: state.persistedBytes,
        producerActive: false,
      );
    }
  }

  void _debugLogNativeMediaFailure(
    String url,
    MediaIoWorkerAttemptResult result,
  ) {
    assert(() {
      final uri = Uri.tryParse(url);
      final endpoint = uri == null
          ? '<invalid endpoint>'
          : uri.hasPort
              ? '${uri.host}:${uri.port}'
              : uri.host;
      debugPrint(
        '[playback-io] native download failed for $endpoint '
        'stage=${result.failureStage ?? 'unknown'} '
        'response=${result.responseReceived ?? false} '
        'http=${result.statusCode ?? 0} '
        'win32=${result.platformErrorCode ?? 0}'
        '${result.errorMessage == null ? '' : ': ${result.errorMessage}'}',
      );
      return true;
    }());
  }

  Future<_DownloadAttemptResult> _downloadToCacheInWorker({
    required PlaybackMediaIoWorker worker,
    required String url,
    required String localPath,
    required MediaAsset asset,
    required _PreemptiblePermitLease connectionLease,
  }) async {
    final state = _downloadStateFor(asset);
    final window = _videos[localPath];
    try {
      if (connectionLease.preemptRequested) {
        return _DownloadAttemptResult.preempted;
      }
      state.lastError = null;
      state.complete = false;
      final operation = await worker.startDownload(
        url: url,
        localPath: localPath,
        headers: asset.headers,
        readyBytes: _videoReadyBytes,
        isVideo: asset.type == MediaAssetType.video,
        onProgress: (progress) {
          _applyIoProgress(state, progress);
          window?.sample(progress);
        },
      );
      window?.transfer = operation;
      _ioMetrics.preemptionHandlerRegistered();
      connectionLease.setPreemptHandler(() {
        _ioMetrics.preemptionRequested();
        operation.cancel();
      });
      if (connectionLease.preemptRequested) operation.cancel();
      final result = await operation.result;
      connectionLease.clearPreemptHandler();
      _ioMetrics.addWorkerDownloadResult(result);
      return _applyIoResult(
        result: result,
        state: state,
        localPath: localPath,
        asset: asset,
      );
    } catch (error) {
      state.lastError = PlaybackAssetDownloadException(
        assetType: asset.type,
        message: '下载连接失败：$error',
      );
      return connectionLease.preemptRequested
          ? _DownloadAttemptResult.preempted
          : _DownloadAttemptResult.failed;
    } finally {
      connectionLease.clearPreemptHandler();
      window?.detach();
    }
  }

  void _applyIoProgress(
    _DownloadState state,
    MediaIoWorkerProgress progress,
  ) {
    state.totalLength = progress.totalLength;
    state.downloadedBytes = progress.downloadedBytes;
    state.persistedBytes = progress.persistedBytes;
    if (progress.etag != null) state.etag = progress.etag;
    state.markSample(progress.sampleBytes ?? progress.downloadedBytes);
    if (progress.available) state.markAvailable();
    _notifyProgressListeners();
  }

  Future<_DownloadAttemptResult> _applyIoResult({
    required MediaIoWorkerAttemptResult result,
    required _DownloadState state,
    required String localPath,
    required MediaAsset asset,
  }) async {
    switch (result.status) {
      case MediaIoWorkerAttemptStatus.preempted:
        return _DownloadAttemptResult.preempted;
      case MediaIoWorkerAttemptStatus.failed:
        state.lastError = PlaybackAssetDownloadException(
          assetType: asset.type,
          statusCode: result.statusCode,
          message: result.errorMessage ?? '下载失败',
        );
        return result.failureStage == 'source_changed'
            ? _DownloadAttemptResult.sourceChanged
            : _DownloadAttemptResult.failed;
      case MediaIoWorkerAttemptStatus.finished:
        final actualLength = result.actualLength;
        if (actualLength <= 0) {
          state.lastError = PlaybackAssetDownloadException(
            assetType: asset.type,
            message: '下载完成但文件为空',
          );
          return _DownloadAttemptResult.failed;
        }
        state.complete = true;
        state.totalLength = actualLength;
        state.downloadedBytes = actualLength;
        state.persistedBytes = actualLength;
        state.markAvailable();
        state.markSample(actualLength);
        _notifyProgressListeners();
        _mediaIoWorker?.updateStreamAssetState(
          localPath: localPath,
          totalLength: actualLength,
          persistedBytes: actualLength,
          producerActive: false,
        );
        await _promoteCompletedPart(asset, File('$localPath.part'));
        return _DownloadAttemptResult.finished;
    }
  }

  Future<void> _ensureStreamServer() async {
    final worker = _mediaIoWorker;
    if (worker != null) {
      final pending = _workerStreamServerFuture ??= worker.ensureServer();
      _workerStreamPort = await pending;
      return;
    }
    final server = _streamServer;
    if (server != null) return;
    final pending = _streamServerFuture;
    if (pending != null) {
      await pending;
      return;
    }

    final future = HttpServer.bind(InternetAddress.loopbackIPv4, 0).then((s) {
      _streamServer = s;
      s.listen(_handleStreamRequest);
      return s;
    });
    _streamServerFuture = future;
    await future;
  }

  String? _localStreamUrlFor(MediaAsset asset) {
    final port =
        _mediaIoWorker != null ? _workerStreamPort : _streamServer?.port;
    if (port == null) return null;
    final token = _registerStreamAsset(asset);
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: port,
      pathSegments: ['cache', token],
      // Loopback-only metadata for Show: a completed file is not
      // network starvation even when a decoder callback is scheduled late.
      queryParameters: {'kirakara-cache': _localPathFor(asset)},
    ).toString();
  }

  String _registerStreamAsset(MediaAsset asset) {
    final token = Uri.encodeComponent(
      '${asset.id}_${asset.type.name}_v${asset.version}',
    );
    _streamAssets[token] = asset;
    return token;
  }

  Future<void> _prepareStreamAsset(MediaAsset asset) async {
    final token = _registerStreamAsset(asset);
    final worker = _mediaIoWorker;
    if (worker == null) return;
    final url = await _resolvedRemoteUrlFor(asset) ??
        (asset.uri.isScheme('file') ? asset.uri.toString() : null);
    if (url == null) return;
    await worker.registerStreamAsset(
      token: token,
      localPath: _localPathFor(asset),
      url: url,
      headers: asset.headers,
    );
    final state = _downloadStateFor(asset);
    worker.updateStreamAssetState(
      localPath: _localPathFor(asset),
      totalLength: state.totalLength,
      persistedBytes: state.persistedBytes,
      producerActive: !state.complete && !state.failed,
    );
  }

  Future<void> _handleStreamRequest(HttpRequest request) async {
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        request.response.statusCode = HttpStatus.methodNotAllowed;
        await request.response.close();
        return;
      }
      if (request.uri.pathSegments.length != 2 ||
          request.uri.pathSegments.first != 'cache') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final token = request.uri.pathSegments[1];
      final asset = _streamAssets[token];
      if (asset == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      // 不在此触发下载——视频下载由 ensurePlaybackAssets 统一管理

      final totalLength = await _waitForTotalLength(asset);
      if (totalLength == null || totalLength <= 0) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        request.response.headers.set(HttpHeaders.retryAfterHeader, '1');
        await request.response.close();
        return;
      }

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final range = rangeHeader == null
          ? (start: 0, end: totalLength - 1, partial: false)
          : _parseRequestRange(rangeHeader, totalLength);
      if (range == null) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes */$totalLength');
        request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        await request.response.close();
        return;
      }

      if (request.method == 'GET' &&
          await _shouldProxyRemote(asset, range.start)) {
        await _proxyRemoteRange(
          request: request,
          asset: asset,
          rangeHeader: rangeHeader,
        );
        return;
      }

      final contentLength = range.end - range.start + 1;
      final contentType = _contentTypeFor(asset.uri.path);
      request.response.statusCode =
          range.partial ? HttpStatus.partialContent : HttpStatus.ok;
      request.response.headers.contentType = ContentType.parse(contentType);
      request.response.headers.contentLength = contentLength;
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (range.partial) {
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.start}-${range.end}/$totalLength',
        );
      }

      if (request.method == 'HEAD') {
        await request.response.close();
        return;
      }

      await _writeCachedRange(
        response: request.response,
        asset: asset,
        start: range.start,
        end: range.end,
      );
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  ({int start, int end, bool partial})? _parseRequestRange(
    String header,
    int size,
  ) {
    final parsed = _parseRange(header, size);
    if (parsed == null) return null;
    return (start: parsed.start, end: parsed.end, partial: true);
  }

  ({int start, int end})? _parseRange(String header, int size) {
    if (!header.startsWith('bytes=') || size <= 0) return null;
    var spec = header.substring('bytes='.length);
    final comma = spec.indexOf(',');
    if (comma >= 0) spec = spec.substring(0, comma);
    spec = spec.trim();
    if (!spec.contains('-')) return null;
    final dash = spec.indexOf('-');
    final startText = spec.substring(0, dash);
    final endText = spec.substring(dash + 1);
    try {
      final int start;
      final int end;
      if (startText.isEmpty) {
        final suffix = int.parse(endText);
        if (suffix <= 0) return null;
        start = (size - suffix).clamp(0, size - 1);
        end = size - 1;
      } else {
        start = int.parse(startText);
        end = endText.isEmpty ? size - 1 : int.parse(endText);
      }
      if (start < 0 || start >= size || end < start) return null;
      return (start: start, end: end.clamp(start, size - 1));
    } on FormatException {
      return null;
    }
  }

  Future<int?> _waitForTotalLength(MediaAsset asset) async {
    final localFile = File(_localPathFor(asset));
    if (await localFile.exists()) return localFile.length();

    final state = _downloadStateFor(asset);
    for (var i = 0; i < 200; i++) {
      final known = state.totalLength;
      if (known != null && known > 0) return known;
      if (await localFile.exists()) return localFile.length();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return null;
  }

  Future<bool> _shouldProxyRemote(MediaAsset asset, int rangeStart) async {
    if (await File(_localPathFor(asset)).exists()) return false;
    final available = await _availableCachedBytes(asset);
    // MF may request MP4 tail metadata before the sequential download reaches
    // it. Do not block the local cache server for those far-ahead reads.
    const maxWaitAheadBytes = 512 * 1024;
    return rangeStart > available + maxWaitAheadBytes;
  }

  Future<int> _availableCachedBytes(MediaAsset asset) async {
    final file = await _readableFileFor(asset);
    if (file == null) return 0;
    try {
      return await file.length();
    } on FileSystemException {
      final localFile = File(_localPathFor(asset));
      return await localFile.exists() ? await localFile.length() : 0;
    }
  }

  Future<void> _proxyRemoteRange({
    required HttpRequest request,
    required MediaAsset asset,
    required String? rangeHeader,
  }) async {
    final url = await _resolvedRemoteUrlFor(asset);
    if (url == null) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }

    final release = await _reserveProxy(_localPathFor(asset),
        request.response.done.then<void>((_) {}, onError: (_) {}));
    if (release == null) return;
    final remoteRequest = http.Request('GET', Uri.parse(url));
    remoteRequest.headers.addAll(asset.headers);
    if (rangeHeader != null) {
      remoteRequest.headers[HttpHeaders.rangeHeader] = rangeHeader;
    }

    http.StreamedResponse? remoteResponse;
    try {
      remoteResponse = await _mediaHttp.send(remoteRequest);
      request.response.statusCode = remoteResponse.statusCode;
      final contentType = remoteResponse.headers[HttpHeaders.contentTypeHeader];
      if (contentType != null) {
        request.response.headers.contentType = ContentType.parse(contentType);
      }
      final contentLength = remoteResponse.contentLength;
      if (contentLength != null && contentLength >= 0) {
        request.response.headers.contentLength = contentLength;
      }
      for (final header in const [
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.contentRangeHeader,
      ]) {
        final value = remoteResponse.headers[header];
        if (value != null) request.response.headers.set(header, value);
      }

      if (request.method == 'HEAD') {
        await request.response.close();
        return;
      }

      _ioMetrics.remoteProxyOpened(contentLength);
      await request.response.addStream(remoteResponse.stream);
      await request.response.close();
    } catch (_) {
      try {
        await request.response.close();
      } catch (_) {}
    } finally {
      release();
    }
  }

  Future<void> _writeCachedRange({
    required HttpResponse response,
    required MediaAsset asset,
    required int start,
    required int end,
  }) async {
    final source = await _readableFileFor(asset);
    if (source == null) {
      await response.close();
      return;
    }

    final completedPath = _localPathFor(asset);
    if (source.path == completedPath) {
      _ioMetrics.completedFileStreamOpened(end - start + 1);
      await response.addStream(source.openRead(start, end + 1));
      await response.close();
      return;
    }

    final RandomAccessFile raf;
    try {
      raf = await source.open();
    } on FileSystemException {
      final completedFile = File(completedPath);
      if (await completedFile.exists()) {
        _ioMetrics.completedFileStreamOpened(end - start + 1);
        await response.addStream(completedFile.openRead(start, end + 1));
        await response.close();
        return;
      }
      rethrow;
    }
    try {
      await raf.setPosition(start);
      var remaining = end - start + 1;
      var readPosition = start;
      var lastGrowthAt = DateTime.now();
      const chunkSize = 256 * 1024;
      const noGrowthTimeout = Duration(seconds: 5);
      while (remaining > 0) {
        final currentLen = await raf.length();
        final available = (currentLen - readPosition).clamp(0, remaining);
        if (available <= 0) {
          // Do not pin SourceReader forever when the producer stalls. Bytes
          // already on disk have been flushed to the client; after five
          // seconds close this truncated response so MF can reconnect.
          if (DateTime.now().difference(lastGrowthAt) >= noGrowthTimeout) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
          continue;
        }
        lastGrowthAt = DateTime.now();
        final toRead = available > chunkSize ? chunkSize : available;
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;
        response.add(chunk);
        // 读到多少就立刻推给下游（MF SourceReader）。不刷新的话，响应会在
        // 缓冲区里停留到整段写完，渐进读取会退化成“等整条下载完才出字节”。
        await response.flush();
        _ioMetrics.progressiveFlush(chunk.length);
        remaining -= chunk.length;
        readPosition += chunk.length;
      }
      await response.flush();
      _ioMetrics.progressiveFinalFlush();
    } finally {
      await raf.close();
    }
    await response.close();
  }

  Future<File?> _readableFileFor(MediaAsset asset) async {
    final localFile = File(_localPathFor(asset));
    if (await localFile.exists()) return localFile;
    final partFile = File('${_localPathFor(asset)}.part');
    if (await partFile.exists()) return partFile;
    return null;
  }

  int? _expectedLength(http.StreamedResponse response, int existingBytes) {
    final contentRange = response.headers[HttpHeaders.contentRangeHeader];
    if (contentRange != null) {
      final match = RegExp(r'bytes\s+\d+-\d+/(\d+)', caseSensitive: false)
          .firstMatch(contentRange);
      if (match != null) return int.tryParse(match.group(1)!);
    }
    final contentLength = response.contentLength;
    if (contentLength == null || contentLength < 0) return null;
    return existingBytes + contentLength;
  }

  int _readyThresholdFor(MediaAsset asset, int? totalLength) {
    if (asset.type != MediaAssetType.video) return 1;
    final total = totalLength;
    if (total != null && total > 0 && total < _videoReadyBytes) return total;
    return _videoReadyBytes;
  }

  _DownloadState _downloadStateFor(MediaAsset asset) =>
      _downloadStates.putIfAbsent(_localPathFor(asset), _DownloadState.new);

  File? _completedPartFor(MediaAsset asset) {
    final state = _downloadStateFor(asset);
    if (!state.complete) return null;
    final partFile = File('${_localPathFor(asset)}.part');
    if (!partFile.existsSync()) return null;
    final length = partFile.lengthSync();
    final expected = state.totalLength;
    if (length <= 0 || (expected != null && length < expected)) return null;
    return partFile;
  }

  Future<void> _promoteCompletedPart(
    MediaAsset asset,
    File partFile,
  ) async {
    final localPath = _localPathFor(asset);
    final localFile = File(localPath);
    try {
      if (await localFile.exists()) {
        asset.cachedPath = localPath;
        return;
      }
      await partFile.rename(localPath);
      asset.cachedPath = localPath;
    } on FileSystemException {
      // The loopback stream may still be serving this file to MF. The `.part`
      // already contains the complete resource and remains the readable source
      // until a later ensure call can promote it.
    }
  }

  _AssetProgress _progressForAsset(MediaAsset asset) {
    if (asset.uri.isScheme('file')) {
      final path = asset.uri.toFilePath(windows: Platform.isWindows);
      final file = File(path);
      final length = file.existsSync() ? file.lengthSync() : 0;
      return _AssetProgress(
        totalBytes: length,
        downloadedBytes: length,
        bytesPerSecond: 0,
        isComplete: length > 0,
        isFailed: length <= 0,
        errorMessage: length <= 0 ? '本地文件不存在' : null,
      );
    }

    final localFile = File(_localPathFor(asset));
    if (localFile.existsSync()) {
      final length = localFile.lengthSync();
      return _AssetProgress(
        totalBytes: length,
        downloadedBytes: length,
        bytesPerSecond: 0,
        isComplete: true,
        isFailed: false,
      );
    }

    final state = _downloadStateFor(asset);
    // 活动下载的每个数据块都会更新 downloadedBytes，因此无需在每次 UI 重建
    // 里做同步 stat；只有本会话尚无字节状态时（例如遗留的 .part）才查磁盘。
    var downloaded = state.downloadedBytes;
    if (downloaded <= 0) {
      final partFile = File('${_localPathFor(asset)}.part');
      if (partFile.existsSync()) downloaded = partFile.lengthSync();
    }
    return _AssetProgress(
      totalBytes: state.totalLength,
      downloadedBytes: downloaded,
      bytesPerSecond: state.bytesPerSecond,
      isComplete: state.complete && !state.failed,
      isFailed: state.failed,
      errorMessage: state.error?.toString(),
    );
  }

  String _contentTypeFor(String path) {
    switch (p.extension(path).toLowerCase()) {
      case '.m4s' when Platform.isMacOS || Platform.isIOS:
      case '.mp4':
        return 'video/mp4';
      case '.m4v':
        return 'video/x-m4v';
      case '.webm':
        return 'video/webm';
      case '.mov':
        return 'video/quicktime';
      default:
        return 'application/octet-stream';
    }
  }

  bool _isAudio(MediaAssetType type) =>
      type == MediaAssetType.vocal || type == MediaAssetType.accompaniment;

  bool _isPlaybackAsset(MediaAsset asset) => asset.type != MediaAssetType.cover;

  bool _isOptionalAsset(MediaAsset asset) => asset.type == MediaAssetType.cover;

  static String _assetTypeLabel(MediaAssetType type) => switch (type) {
        MediaAssetType.video => '视频',
        MediaAssetType.vocal => '原唱',
        MediaAssetType.accompaniment => '伴奏',
        MediaAssetType.lyric => 'KRL',
        MediaAssetType.cover => '封面',
      };

  /// 合并并发下载的进度通知，避免逐块重建点歌列表和查询文件。
  static const _progressNotifyInterval = Duration(milliseconds: 120);
  DateTime? _lastProgressNotifyAt;
  Timer? _progressNotifyTimer;

  void _notifyProgressListeners() {
    if (_disposed) return;
    final now = DateTime.now();
    final last = _lastProgressNotifyAt;
    if (last == null || now.difference(last) >= _progressNotifyInterval) {
      _lastProgressNotifyAt = now;
      notifyListeners();
      return;
    }
    _progressNotifyTimer ??= Timer(_progressNotifyInterval, () {
      _progressNotifyTimer = null;
      if (_disposed) return;
      _lastProgressNotifyAt = DateTime.now();
      notifyListeners();
    });
  }

  /// 清理所有缓存文件。
  void clear() {
    var deleted = !_cacheDir.existsSync();
    try {
      if (_cacheDir.existsSync()) {
        _cacheDir.deleteSync(recursive: true);
      }
      deleted = !_cacheDir.existsSync();
    } catch (_) {}
    // Native decoders can still own media handles while the Flutter widget
    // tree is shutting down. Keep the marker in that case so the Windows
    // runner can retry after the engine has been destroyed.
    if (deleted) {
      _deleteSessionMarker();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final video in _videos.values) {
      video.revoke();
    }
    _activeAssets.clear();
    _progressNotifyTimer?.cancel();
    _progressNotifyTimer = null;
    _downloadConnectionPool.dispose();
    _http.close();
    _mediaHttp.close();
    unawaited(_mediaIoWorker?.dispose());
    _mediaIoWorker = null;
    _nativeMediaIo?.dispose();
    _nativeMediaIo = null;
    unawaited(_streamServer?.close(force: true));
    _streamServer = null;
    super.dispose();
  }
}

/// Immutable, process-local media I/O counters.
class PlaybackAssetIoDiagnostics {
  const PlaybackAssetIoDiagnostics({
    required this.receivedChunks,
    required this.receivedBytes,
    required this.writeCalls,
    required this.writtenBytes,
    required this.preemptionHandlers,
    required this.preemptions,
    required this.bufferedBytes,
    required this.peakBufferedBytes,
    required this.activeConnections,
    required this.peakActiveConnections,
    required this.remoteProxyStreams,
    required this.remoteProxyBytes,
    required this.completedFileStreams,
    required this.completedFileBytes,
    required this.progressiveFlushes,
    required this.progressiveBytes,
  });

  final int receivedChunks;
  final int receivedBytes;
  final int writeCalls;
  final int writtenBytes;
  final int preemptionHandlers;
  final int preemptions;
  final int bufferedBytes;
  final int peakBufferedBytes;
  final int activeConnections;
  final int peakActiveConnections;
  final int remoteProxyStreams;
  final int remoteProxyBytes;
  final int completedFileStreams;
  final int completedFileBytes;
  final int progressiveFlushes;
  final int progressiveBytes;

  @override
  String toString() => 'received=$receivedBytes/$receivedChunks '
      'writes=$writtenBytes/$writeCalls '
      'buffered=$bufferedBytes peakBuffered=$peakBufferedBytes '
      'connections=$activeConnections peakConnections=$peakActiveConnections '
      'preemptions=$preemptions handlers=$preemptionHandlers '
      'proxy=$remoteProxyBytes/$remoteProxyStreams '
      'fileStream=$completedFileBytes/$completedFileStreams '
      'progressive=$progressiveBytes/$progressiveFlushes';
}

class _PlaybackAssetIoMetrics {
  int receivedChunks = 0;
  int receivedBytes = 0;
  int writeCalls = 0;
  int writtenBytes = 0;
  int preemptionHandlers = 0;
  int preemptions = 0;
  int bufferedBytes = 0;
  int peakBufferedBytes = 0;
  int activeConnections = 0;
  int peakActiveConnections = 0;
  int remoteProxyStreams = 0;
  int remoteProxyBytes = 0;
  int completedFileStreams = 0;
  int completedFileBytes = 0;
  int progressiveFlushes = 0;
  int progressiveBytes = 0;

  void receivedChunk(int length) {
    receivedChunks++;
    receivedBytes += length;
  }

  void writeCompleted(int length) {
    writeCalls++;
    writtenBytes += length;
  }

  void preemptionHandlerRegistered() => preemptionHandlers++;
  void preemptionRequested() => preemptions++;

  void bufferedBytesChanged(int delta) {
    bufferedBytes += delta;
    if (bufferedBytes > peakBufferedBytes) peakBufferedBytes = bufferedBytes;
    assert(bufferedBytes >= 0);
  }

  void connectionOpened() {
    activeConnections++;
    if (activeConnections > peakActiveConnections) {
      peakActiveConnections = activeConnections;
    }
  }

  void connectionClosed() {
    activeConnections--;
    assert(activeConnections >= 0);
  }

  void remoteProxyOpened(int? length) {
    remoteProxyStreams++;
    if (length != null && length > 0) remoteProxyBytes += length;
  }

  void completedFileStreamOpened(int length) {
    completedFileStreams++;
    completedFileBytes += length;
  }

  void progressiveFlush(int length) {
    progressiveFlushes++;
    progressiveBytes += length;
  }

  void progressiveFinalFlush() => progressiveFlushes++;

  void addWorkerDownloadResult(MediaIoWorkerAttemptResult result) {
    receivedChunks += result.receivedChunks;
    receivedBytes += result.receivedBytes;
    writeCalls += result.writeCalls;
    writtenBytes += result.writtenBytes;
    if (result.peakBufferedBytes > peakBufferedBytes) {
      peakBufferedBytes = result.peakBufferedBytes;
    }
  }

  void addWorkerServerMetrics(MediaIoWorkerServerMetrics metrics) {
    remoteProxyStreams += metrics.remoteProxyStreams;
    remoteProxyBytes += metrics.remoteProxyBytes;
    completedFileStreams += metrics.completedFileStreams;
    completedFileBytes += metrics.completedFileBytes;
    progressiveFlushes += metrics.progressiveFlushes;
    progressiveBytes += metrics.progressiveBytes;
  }

  PlaybackAssetIoDiagnostics snapshot() => PlaybackAssetIoDiagnostics(
        receivedChunks: receivedChunks,
        receivedBytes: receivedBytes,
        writeCalls: writeCalls,
        writtenBytes: writtenBytes,
        preemptionHandlers: preemptionHandlers,
        preemptions: preemptions,
        bufferedBytes: bufferedBytes,
        peakBufferedBytes: peakBufferedBytes,
        activeConnections: activeConnections,
        peakActiveConnections: peakActiveConnections,
        remoteProxyStreams: remoteProxyStreams,
        remoteProxyBytes: remoteProxyBytes,
        completedFileStreams: completedFileStreams,
        completedFileBytes: completedFileBytes,
        progressiveFlushes: progressiveFlushes,
        progressiveBytes: progressiveBytes,
      );
}

/// One sampling window per video, driven by the existing progress messages.
/// Never wait for multiple slots. A denied or revoked loan leaves the GET alone.
class _VideoWindow {
  _VideoWindow(this.cache, this.songId, this.path, this.state);
  final PlaybackAssetCache cache;
  final String songId;
  final String path;
  final _DownloadState state;
  final _clock = Stopwatch();
  VideoRangeTransfer? transfer;
  Completer<void>? _cancel;
  int _baselineMs = 0, _primary = 0;
  int? _waitingSince;
  int _retryAt = 0;
  int _target = 1;
  bool _probe = true;
  bool _disabled = false;
  double _singleRate = 0;
  int _confirmAt = 0, _before = 0, _started = 0;

  int get rank => cache._songPriorities[songId] ?? 2;

  // Each queued video owns its own range window. Rank 4 is a retired job
  // finishing its primary transfer after removal from the queue.
  bool get eligible => !cache._disposed && !state.complete && rank < 4;

  void revoke() {
    final cancel = _cancel;
    if (cancel == null || cancel.isCompleted) return;
    cancel.complete();
    transfer?.revoke();
  }

  void detach() {
    revoke();
    transfer = null;
    _clock.stop();
    _clock.reset();
    _confirmAt = 0;
    _waitingSince = null;
    _baselineMs = 0;
    _retryAt = 0;
  }

  void _coolDown() {
    _retryAt = _clock.elapsedMilliseconds + 5000;
    _confirmAt = 0;
    _probe = true;
    _target = 1;
  }

  void sample(MediaIoWorkerProgress progress) {
    final total = progress.totalLength;
    final primary = progress.primaryBytes;
    final operation = transfer;
    if (_disabled ||
        operation == null ||
        primary == null ||
        progress.etag == null ||
        total == null ||
        total < 4 * mediaMiB) {
      return;
    }
    if (!_clock.isRunning) {
      _clock.start();
      _primary = primary;
      return;
    }
    if (_cancel != null || !eligible) return;
    final now = _clock.elapsedMilliseconds;
    final elapsed = now - _baselineMs;
    final committed = progress.persistedBytes;
    if (rank == 0 &&
        (cache._bufferingSongId == songId ||
            (cache._mediaIoWorker?.waitingForBytes(path) ?? false))) {
      _waitingSince ??= now;
    } else {
      _waitingSince = null;
    }
    if (_confirmAt != 0) {
      // Finish the comparison only after the new continuous prefix is visible.
      // A burst of speculative traffic alone is not a throughput gain.
      if (committed < _confirmAt || now == _started) return;
      final rate = (committed - _before) * 1000 / (now - _started);
      if (rate < _singleRate * 1.08) {
        _coolDown();
        return;
      }
      // Re-evaluate the primary rate too. Don't keep borrowing after a
      // congested connection recovers just because the first sample was slow.
      if (elapsed > 0) _singleRate = (primary - _primary) * 1000 / elapsed;
      _primary = primary;
      _baselineMs = now;
      _confirmAt = 0;
      _probe = false;
      if (_target < 3) _target++;
    } else {
      if (elapsed < 900) return;
      _singleRate = (primary - _primary) * 1000 / elapsed;
      _primary = primary;
      _baselineMs = now;
    }
    final duration = state.videoDuration.inMilliseconds;
    final demand = duration > 0 ? total * 1150 / duration : 512 * 1024;
    final starved = _waitingSince != null && now - _waitingSince! >= 500;
    if (now < _retryAt ||
        _singleRate <= 0 ||
        (_singleRate >= demand && !starved)) {
      return;
    }
    if (VideoRangePlan.maxHelpers(total - progress.downloadedBytes) == 0) {
      return;
    }
    unawaited(_borrow(operation, total, starved));
  }

  Future<void> _borrow(
      VideoRangeTransfer operation, int total, bool starved) async {
    final cancel = _cancel = Completer<void>();
    final pool = cache._downloadConnectionPool;
    final leases = <_PreemptiblePermitLease>[];
    // Back-of-queue helpers only use spare connections. They must not
    // preempt a primary download, including their own.
    int sparePriority() => rank == 0 ? 3 : 4 + rank;
    int priority() => rank == 0 && starved ? 1 : sparePriority();
    void hold(_PreemptiblePermitLease lease) {
      leases.add(lease);
      cache._ioMetrics.connectionOpened();
      lease.setPreemptHandler(revoke);
    }

    try {
      final first = rank >= 2
          ? pool.tryBorrow(sparePriority, path)
          : await pool.acquire(
              priority: priority, videoPath: path, cancel: cancel.future);
      if (first == null) return;
      if (first.preemptRequested ||
          cancel.isCompleted ||
          !eligible ||
          operation != transfer) {
        first.release();
        return;
      }
      hold(first);
      final remaining = total - state.downloadedBytes;
      final maxHelpers = VideoRangePlan.maxHelpers(remaining);
      if (maxHelpers == 0) return;
      final target = starved && !_probe ? 3 : _target;
      while (leases.length < target && leases.length < maxHelpers) {
        final extra = pool.tryBorrow(sparePriority, path);
        if (extra == null) break;
        hold(extra);
      }
      _before = state.downloadedBytes;
      _started = _clock.elapsedMilliseconds;
      final plan = VideoRangePlan.plan(remaining, leases.length, probe: _probe);
      final used = await operation.accelerate(plan);
      if (cancel.isCompleted || operation != transfer) return;
      if (used == rangeRejected) {
        _disabled = true;
      } else if (used == 0) {
        _coolDown();
      } else {
        _confirmAt = _before + plan.gap + used;
      }
    } catch (_) {
      // Losing speculation is not a failure of the primary stream.
      if (!cancel.isCompleted && operation == transfer) _coolDown();
    } finally {
      for (final lease in leases) {
        cache._ioMetrics.connectionClosed();
        lease.release();
      }
      if (!cancel.isCompleted) cancel.complete();
      _cancel = null;
    }
  }
}

class _DownloadState {
  Duration videoDuration = Duration.zero;
  String? etag;
  int? totalLength;
  int downloadedBytes = 0;
  int persistedBytes = 0;
  double bytesPerSecond = 0;
  bool complete = false;
  bool available = false;
  Object? lastError;
  Object? error;
  Completer<void>? _availability;
  int _lastSampleBytes = 0;
  DateTime? _lastSampleAt;

  bool get failed => error != null;

  Future<void> get whenAvailable {
    if (available) return Future.value();
    final failure = error;
    if (failure != null) return Future<void>.error(failure);
    return (_availability ??= Completer<void>()).future;
  }

  void markAvailable() {
    available = true;
    error = null;
    lastError = null;
    final availability = _availability;
    if (availability != null && !availability.isCompleted) {
      availability.complete();
    }
  }

  void markFailed(Object failure) {
    complete = false;
    bytesPerSecond = 0;
    error = failure;
    lastError = failure;
    final availability = _availability;
    if (availability != null && !availability.isCompleted) {
      availability.completeError(failure);
    }
  }

  void resetFailure() {
    error = null;
    lastError = null;
    if (!available) _availability = null;
  }

  void markSample(int bytes) {
    final now = DateTime.now();
    final lastAt = _lastSampleAt;
    if (lastAt != null) {
      final elapsed = now.difference(lastAt).inMilliseconds;
      final delta = bytes - _lastSampleBytes;
      if (elapsed >= 250 && delta >= 0) {
        bytesPerSecond = delta * 1000 / elapsed;
        _lastSampleAt = now;
        _lastSampleBytes = bytes;
      }
      return;
    }
    _lastSampleAt = now;
    _lastSampleBytes = bytes;
  }
}

enum _DownloadAttemptResult { finished, preempted, failed, sourceChanged }

/// 全资源共用一个并发池。同一视频的主下载、分段和播放器回源合计最多四路。
///
/// 如果池已满而更高优先级任务正在等待，最新、最低优先级的活动连接会收到
/// 抢占信号。下载循环随即取消响应流并保留 `.part`，重新排队后通过 Range
/// 继续拉取。
class _AsyncPreemptivePermitPool {
  _AsyncPreemptivePermitPool(this._limit);

  final int _limit;
  static const _videoLimit = 4;
  final List<_PreemptivePermitRequest> _waiters = [];
  final Set<_PreemptiblePermitLease> _active = {};
  int _sequence = 0;
  bool _disposed = false;

  Future<_PreemptiblePermitLease> acquire({
    required int Function() priority,
    String? videoPath,
    Future<void>? cancel,
  }) {
    if (_disposed) {
      return Future.value(_PreemptiblePermitLease.cancelled(priority));
    }
    final request = _PreemptivePermitRequest(
      priority: priority,
      videoPath: videoPath,
      sequence: _sequence++,
    );
    _waiters.add(request);
    cancel?.then((_) {
      if (_waiters.remove(request)) {
        request.completer.complete(_PreemptiblePermitLease.cancelled(priority));
      }
    });
    _schedule();
    return request.completer.future;
  }

  bool _videoFull(String path) =>
      _active.where((lease) => lease.videoPath == path).length >= _videoLimit;

  _PreemptiblePermitLease? tryBorrow(
      int Function() priority, String videoPath) {
    if (_disposed ||
        _active.length >= _limit ||
        _videoFull(videoPath) ||
        _waiters.any((w) => w.videoPath == null || !_videoFull(w.videoPath!))) {
      return null;
    }
    return _grant(priority, _sequence++, videoPath);
  }

  _PreemptiblePermitLease _grant(
      int Function() priority, int sequence, String? videoPath) {
    late final _PreemptiblePermitLease lease;
    lease = _PreemptiblePermitLease(
      priority: priority,
      sequence: sequence,
      videoPath: videoPath,
      onRelease: () {
        if (_active.remove(lease)) _schedule();
      },
    );
    _active.add(lease);
    return lease;
  }

  void prioritiesChanged() => _schedule();

  void _schedule() {
    if (_disposed || _waiters.isEmpty) return;
    _sortWaiters();

    // A fifth request for one video can reclaim its own helper, but must
    // neither block a different song nor evict one of its connections.
    final blocked = <String, List<_PreemptivePermitRequest>>{};
    final global = <_PreemptivePermitRequest>[];
    for (final request in _waiters) {
      final path = request.videoPath;
      if (path != null && _videoFull(path)) {
        (blocked[path] ??= []).add(request);
      } else if (_active.length >= _limit) {
        global.add(request);
      } else {
        request.completer
            .complete(_grant(request.priority, request.sequence, path));
      }
    }
    _waiters.removeWhere((request) => request.completer.isCompleted);
    for (final entry in blocked.entries) {
      _requestPreemptions(
          entry.value, _active.where((lease) => lease.videoPath == entry.key));
    }
    if (global.isNotEmpty) _requestPreemptions(global, _active);
  }

  void _sortWaiters() {
    _waiters.sort((a, b) {
      final byPriority = a.priority().compareTo(b.priority());
      return byPriority != 0 ? byPriority : a.sequence.compareTo(b.sequence);
    });
  }

  void _requestPreemptions(List<_PreemptivePermitRequest> waiters,
      Iterable<_PreemptiblePermitLease> leases) {
    final pendingPreemptions =
        leases.where((lease) => lease.preemptRequested).length;
    if (pendingPreemptions >= waiters.length) return;

    final candidates = leases
        .where((lease) => !lease.preemptRequested)
        .toList(growable: false)
      ..sort((a, b) {
        final byPriority = b.priority().compareTo(a.priority());
        return byPriority != 0 ? byPriority : b.sequence.compareTo(a.sequence);
      });
    final unmatchedWaiters = waiters.skip(pendingPreemptions).toList();
    final count = candidates.length < unmatchedWaiters.length
        ? candidates.length
        : unmatchedWaiters.length;
    for (var i = 0; i < count; i++) {
      final waiter = unmatchedWaiters[i];
      final active = candidates[i];
      if (waiter.priority() >= active.priority()) break;
      active.requestPreempt();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final lease in _active) {
      lease.requestPreempt();
    }
    for (final request in _waiters) {
      if (!request.completer.isCompleted) {
        request.completer.complete(
          _PreemptiblePermitLease.cancelled(request.priority),
        );
      }
    }
    _waiters.clear();
  }
}

class _PreemptivePermitRequest {
  _PreemptivePermitRequest({
    required this.priority,
    required this.videoPath,
    required this.sequence,
  });

  final int Function() priority;
  final String? videoPath;
  final int sequence;
  final Completer<_PreemptiblePermitLease> completer =
      Completer<_PreemptiblePermitLease>();
}

class _PreemptiblePermitLease {
  _PreemptiblePermitLease({
    required this.priority,
    required this.videoPath,
    required this.sequence,
    required void Function() onRelease,
  }) : _onRelease = onRelease;

  _PreemptiblePermitLease.cancelled(this.priority)
      : sequence = -1,
        videoPath = null,
        _onRelease = _noop,
        _preemptRequested = true;

  final int Function() priority;
  final String? videoPath;
  final int sequence;
  final void Function() _onRelease;
  void Function()? _preemptHandler;
  bool _preemptRequested = false;
  bool _released = false;

  bool get preemptRequested => _preemptRequested;

  void setPreemptHandler(void Function() handler) {
    assert(_preemptHandler == null);
    _preemptHandler = handler;
    if (_preemptRequested) handler();
  }

  void clearPreemptHandler() => _preemptHandler = null;

  void requestPreempt() {
    if (_preemptRequested) return;
    _preemptRequested = true;
    _preemptHandler?.call();
  }

  void release() {
    if (_released) return;
    _released = true;
    _preemptHandler = null;
    _onRelease();
  }

  static void _noop() {}
}

typedef BufferingDownload = ({int bytesPerSecond, bool waitingForBytes});

class PlaybackAssetProgress {
  const PlaybackAssetProgress({
    required this.totalBytes,
    required this.downloadedBytes,
    required this.bytesPerSecond,
    required this.knownAssets,
    required this.completeAssets,
    required this.assetCount,
    required this.failedAssets,
    this.errorMessage,
  });

  final int totalBytes;
  final int downloadedBytes;
  final double bytesPerSecond;
  final int knownAssets;
  final int completeAssets;
  final int assetCount;
  final int failedAssets;
  final String? errorMessage;

  double? get fraction =>
      totalBytes <= 0 ? null : (downloadedBytes / totalBytes).clamp(0.0, 1.0);

  bool get hasFailed => failedAssets > 0;
  bool get isComplete =>
      !hasFailed && assetCount > 0 && completeAssets >= assetCount;
}

class _AssetProgress {
  const _AssetProgress({
    required this.totalBytes,
    required this.downloadedBytes,
    required this.bytesPerSecond,
    required this.isComplete,
    this.isFailed = false,
    this.errorMessage,
  });

  final int? totalBytes;
  final int downloadedBytes;
  final double bytesPerSecond;
  final bool isComplete;
  final bool isFailed;
  final String? errorMessage;
}

class PlaybackAssetDownloadException implements Exception {
  const PlaybackAssetDownloadException({
    this.songId,
    this.assetType,
    this.statusCode,
    required this.message,
  });

  final String? songId;
  final MediaAssetType? assetType;
  final int? statusCode;
  final String message;

  @override
  String toString() {
    final type = assetType == null
        ? ''
        : '${PlaybackAssetCache._assetTypeLabel(assetType!)}：';
    return '$type$message';
  }
}
