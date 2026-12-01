import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../domain/external_song_source.dart';
import '../domain/media_asset.dart';
import '../domain/played_history_entry.dart';
import '../domain/queue_item.dart';
import '../domain/song.dart';
import 'history_replay_song.dart';
import 'playback_asset_cache.dart';
import 'playback_service.dart';

/// Bounded, session-local metadata. Media remains owned by the playback cache.
class PlayedHistoryService extends ChangeNotifier {
  PlayedHistoryService({
    required PlaybackService playbackService,
    required PlaybackAssetCache assetCache,
    required Song? Function(String) findCatalogSong,
    required Future<Song> Function(ExternalSongSource) resolveExternalPart,
    this.maxEntries = 200,
    String? sessionId,
    Duration saveDelay = const Duration(milliseconds: 250),
  })  : assert(maxEntries > 0 && maxEntries <= 200),
        _playback = playbackService,
        _cache = assetCache,
        _findCatalogSong = findCatalogSong,
        _resolveExternalPart = resolveExternalPart,
        _sessionId = sessionId ?? '$pid',
        _saveDelay = saveDelay,
        _file =
            File(p.join(assetCache.cacheDirectoryPath, 'played-history.bin')) {
    _entriesView = UnmodifiableListView(_entries);
    _playback.addDepartureListener(_recordDeparture);
    ready = _load();
  }

  static const _codec = StandardMessageCodec();
  static const _maxSnapshotBytes = 4 * 1024 * 1024;
  final PlaybackService _playback;
  final PlaybackAssetCache _cache;
  final Song? Function(String) _findCatalogSong;
  final Future<Song> Function(ExternalSongSource) _resolveExternalPart;
  final int maxEntries;
  final String _sessionId;
  final Duration _saveDelay;
  final File _file;
  final List<PlayedHistoryEntry> _entries = [];
  final Map<String, HistoryExternalPart> _parts = {};
  // A queued/current replay can share a resolution; history does not keep it alive.
  final Map<String, WeakReference<HistoryReplaySong>> _replays = {};
  late final List<PlayedHistoryEntry> _entriesView;
  late final Future<void> ready;
  Timer? _saveTimer;
  Future<void>? _saving;
  bool _dirty = false;
  bool _disposed = false;
  int _generation = 0;
  int _sequence = 0;
  int _replaySequence = 0;

  List<PlayedHistoryEntry> get entries => _entriesView;
  String get filePath => _file.path;
  @visibleForTesting
  int get externalPartCount => _parts.length;

  void _recordDeparture(QueueItem item) {
    if (_disposed || _entries.any((entry) => entry.queueItemId == item.id)) {
      return;
    }
    final song = item.song;
    ExternalSongSource? source;
    try {
      source = song.externalSource?.compact;
    } on FormatException {
      return;
    }
    if (song.isExternal && source == null) return;
    if (source != null) {
      final hints = song.assets
          .where((a) =>
              a.type == MediaAssetType.video || a.type == MediaAssetType.vocal)
          .take(2)
          .map((a) => HistoryAssetHint(
                id: a.id,
                type: a.type,
                version: a.version,
                relativePath: p.relative(_cache.cachePathForAsset(a),
                    from: _cache.cacheDirectoryPath),
                length: _cache.cachedLengthHint(a),
              ))
          .toList(growable: false);
      if (hints.isEmpty) return;
      _parts[source.key] = HistoryExternalPart(
        source: source,
        assets: hints,
        videoMasterClock: song.videoMasterClock,
      );
    }
    _entries.insert(
        0,
        PlayedHistoryEntry(
          id: ++_sequence,
          queueItemId: item.id.clipHistoryText(128),
          songId: song.id.clipHistoryText(128),
          title: song.title.clipHistoryText(512),
          artistName: (song.artist?.name ?? '未知').clipHistoryText(256),
          category: song.category.clipHistoryText(128),
          endedAt: DateTime.now(),
          durationMs: song.duration?.inMilliseconds,
          code: song.code?.clipHistoryText(128),
          externalPartKey: source?.key,
        ));
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    _changed();
  }

  void remove(int entryId) {
    if (_disposed) return;
    final before = _entries.length;
    _entries.removeWhere((entry) => entry.id == entryId);
    if (_entries.length != before) _changed();
  }

  void _changed() {
    final referenced =
        _entries.map((e) => e.externalPartKey).whereType<String>().toSet();
    _parts.removeWhere((key, _) => !referenced.contains(key));
    _replays.removeWhere(
        (key, value) => !referenced.contains(key) || value.target == null);
    _generation++;
    _dirty = true;
    _scheduleSave();
    notifyListeners();
  }

  /// Resolving media is deferred until the normal download/preload admission.
  /// Thus a long pending queue never relies on a saved signed URL.
  Song songForEntry(PlayedHistoryEntry entry) {
    if (_disposed) throw StateError('已唱会话已结束');
    if (entry.externalPartKey == null) {
      final song = _findCatalogSong(entry.songId);
      if (song == null) throw StateError('当前曲库中找不到这首歌');
      return song;
    }
    final part = _parts[entry.externalPartKey];
    if (part == null) throw StateError('找不到这首外链的分 P 信息');
    final existing = _replays[part.source.key]?.target;
    if (existing != null) return existing;
    final song = HistoryReplaySong(
      display: entry.displaySong(),
      part: part,
      cache: _cache,
      resolve: _resolveExternalPart,
      identity: 'history-${++_replaySequence}',
    );
    _replays[part.source.key] = WeakReference(song);
    return song;
  }

  Future<void> _load() async {
    try {
      if (!await _file.exists() || await _file.length() > _maxSnapshotBytes) {
        return;
      }
      final bytes = await _file.readAsBytes();
      if (_disposed || _generation != 0 || bytes.isEmpty) return;
      final data = _codec.decodeMessage(ByteData.sublistView(bytes)) as Map;
      if (data['version'] != 1 || data['session'] != _sessionId) return;
      final rows = data['entries'] as List;
      final parts = data['parts'] as Map;
      if (rows.length > 200 || parts.length > 200) return;
      final parsedParts = <String, HistoryExternalPart>{};
      for (final raw in parts.values) {
        final part = HistoryExternalPart.fromMap(raw as Map);
        // Hints are relative to this session, including on another drive.
        for (final hint in part.assets) {
          final path =
              p.normalize(p.join(_cache.cacheDirectoryPath, hint.relativePath));
          if (p.isAbsolute(hint.relativePath) ||
              !p.isWithin(
                  p.absolute(_cache.cacheDirectoryPath), p.absolute(path))) {
            throw const FormatException('Invalid history cache path');
          }
        }
        parsedParts[part.source.key] = part;
      }
      final parsedEntries = rows
          .map((raw) => PlayedHistoryEntry.fromMap(raw as Map))
          .take(maxEntries)
          .toList(growable: false);
      if (parsedEntries.any((entry) => entry.id <= 0) ||
          parsedEntries.map((entry) => entry.id).toSet().length !=
              parsedEntries.length) {
        return;
      }
      if (parsedEntries.any((entry) =>
          entry.externalPartKey != null &&
          !parsedParts.containsKey(entry.externalPartKey))) {
        return;
      }
      if (_disposed || _generation != 0) return;
      _entries.addAll(parsedEntries);
      final referenced = _entries.map((e) => e.externalPartKey).toSet();
      _parts.addAll(
          parsedParts..removeWhere((key, _) => !referenced.contains(key)));
      for (final entry in _entries) {
        if (entry.id > _sequence) _sequence = entry.id;
      }
      if (_entries.isNotEmpty) notifyListeners();
    } on Object {
      // A damaged optional history snapshot does not affect playback.
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDelay, () => unawaited(flush()));
  }

  @visibleForTesting
  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final active = _saving;
    if (active != null) {
      await active;
      if (_dirty && !_disposed) await flush();
      return;
    }
    if (_disposed || !_dirty) return;
    _dirty = false;
    _saving = _saveSnapshot();
    try {
      await _saving;
    } finally {
      _saving = null;
      if (_dirty && !_disposed) _scheduleSave();
    }
  }

  Future<void> _saveSnapshot() async {
    final temporary = File('${_file.path}.tmp');
    try {
      final bytes = _codec.encodeMessage({
        'version': 1,
        'session': _sessionId,
        'entries': _entries.map((e) => e.toMap()).toList(growable: false),
        'parts': _parts.map((key, value) => MapEntry(key, value.toMap())),
      })!;
      if (_disposed || !await _file.parent.exists()) return;
      await temporary.writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes));
      if (_disposed) return;
      await temporary.rename(_file.path);
    } on FileSystemException {
      // Best-effort cache, serialized independently of song transitions.
    } finally {
      try {
        if (await temporary.exists()) await temporary.delete();
      } on FileSystemException {
        // The session cleanup may have already removed it.
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _playback.removeDepartureListener(_recordDeparture);
    _saveTimer?.cancel();
    _entries.clear();
    _parts.clear();
    _replays.clear();
    super.dispose();
  }
}
