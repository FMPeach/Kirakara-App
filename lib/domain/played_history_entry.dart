import 'artist.dart';
import 'external_song_source.dart';
import 'media_asset.dart';
import 'song.dart';

/// Metadata only. No Song, parsed lyrics, image bytes, or media URLs are kept.
class PlayedHistoryEntry {
  const PlayedHistoryEntry({
    required this.id,
    required this.queueItemId,
    required this.songId,
    required this.title,
    required this.artistName,
    required this.category,
    required this.endedAt,
    this.durationMs,
    this.code,
    this.externalPartKey,
  });

  final int id;
  final String queueItemId;
  final String songId;
  final String title;
  final String artistName;
  final String category;
  final DateTime endedAt;
  final int? durationMs;
  final String? code;
  final String? externalPartKey;

  Song displaySong() => Song(
        id: songId,
        title: title,
        artist: Artist(id: 'history', name: artistName),
        category: category,
        duration:
            durationMs == null ? null : Duration(milliseconds: durationMs!),
        code: code,
        isExternal: externalPartKey != null,
        assets: const [],
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'queue': queueItemId,
        'song': songId,
        'title': title,
        'artist': artistName,
        'category': category,
        'ended': endedAt.millisecondsSinceEpoch,
        'duration': durationMs,
        'code': code,
        'part': externalPartKey,
      };

  factory PlayedHistoryEntry.fromMap(Map<Object?, Object?> map) =>
      PlayedHistoryEntry(
        id: map['id'] as int,
        queueItemId: (map['queue'] as String).clipHistoryText(128),
        songId: (map['song'] as String).clipHistoryText(128),
        title: (map['title'] as String).clipHistoryText(512),
        artistName: (map['artist'] as String).clipHistoryText(256),
        category: (map['category'] as String).clipHistoryText(128),
        endedAt: DateTime.fromMillisecondsSinceEpoch(map['ended'] as int),
        durationMs: map['duration'] as int?,
        code: (map['code'] as String?)?.clipHistoryText(128),
        externalPartKey: (map['part'] as String?)?.clipHistoryText(128),
      );
}

class HistoryAssetHint {
  const HistoryAssetHint({
    required this.id,
    required this.type,
    required this.version,
    required this.relativePath,
    this.length,
  });

  final String id;
  final MediaAssetType type;
  final int version;
  final String relativePath;
  final int? length;

  Map<String, Object?> toMap() => {
        'id': id,
        'type': type.name,
        'version': version,
        'path': relativePath,
        'length': length,
      };

  factory HistoryAssetHint.fromMap(Map<Object?, Object?> map) {
    final type = MediaAssetType.values.byName(map['type'] as String);
    final path = map['path'] as String;
    final id = map['id'] as String;
    final length = map['length'] as int?;
    if ((type != MediaAssetType.video && type != MediaAssetType.vocal) ||
        path.isEmpty ||
        path.length > 1024 ||
        id.isEmpty ||
        id.length > 128 ||
        (length != null && length <= 0)) {
      throw const FormatException('Invalid history media hint');
    }
    return HistoryAssetHint(
      id: id,
      type: type,
      version: map['version'] as int,
      relativePath: path,
      length: length,
    );
  }
}

class HistoryExternalPart {
  const HistoryExternalPart({
    required this.source,
    required this.assets,
    required this.videoMasterClock,
  });

  final ExternalSongSource source;
  final List<HistoryAssetHint> assets;
  final bool videoMasterClock;

  Map<String, Object?> toMap() => {
        'source': source.toMap(),
        'assets': assets.map((asset) => asset.toMap()).toList(growable: false),
        'videoClock': videoMasterClock,
      };

  factory HistoryExternalPart.fromMap(Map<Object?, Object?> map) {
    final assets = map['assets'] as List;
    if (assets.isEmpty || assets.length > 2) {
      throw const FormatException('Invalid history media count');
    }
    final parsed = List<HistoryAssetHint>.unmodifiable(
        assets.map((asset) => HistoryAssetHint.fromMap(asset as Map)));
    if (parsed.where((asset) => asset.type == MediaAssetType.video).length !=
            1 ||
        parsed.map((asset) => asset.type).toSet().length != parsed.length) {
      throw const FormatException('Invalid history playback roles');
    }
    return HistoryExternalPart(
      source: ExternalSongSource.fromMap(map['source'] as Map),
      assets: parsed,
      videoMasterClock: map['videoClock'] as bool,
    );
  }
}
