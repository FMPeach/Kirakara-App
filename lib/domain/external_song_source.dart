/// The selected part's public identity, independent of expiring media URLs.
class ExternalSongSource {
  const ExternalSongSource({
    required this.videoId,
    required this.cid,
    required this.page,
    required this.partTitle,
    required this.mainTitle,
    required this.ownerName,
    required this.ownerMid,
    required this.durationSeconds,
    required this.quality,
  });

  final String videoId;
  final int cid;
  final int page;
  final String partTitle;
  final String mainTitle;
  final String ownerName;
  final int ownerMid;
  final int durationSeconds;
  final int quality;

  String get key => 'bili-$videoId-$cid-$page';

  Map<String, Object> toMap() => {
        'video': videoId,
        'cid': cid,
        'page': page,
        'partTitle': partTitle,
        'title': mainTitle,
        'owner': ownerName,
        'mid': ownerMid,
        'duration': durationSeconds,
        'quality': quality,
      };

  factory ExternalSongSource.fromMap(Map<Object?, Object?> map) {
    final video = map['video'] as String;
    final cid = map['cid'] as int;
    final page = map['page'] as int;
    if (!RegExp(r'^(BV[0-9A-Za-z]+|av\d+)$').hasMatch(video) ||
        video.length > 48 ||
        cid <= 0 ||
        page <= 0) {
      throw const FormatException('Invalid external part identity');
    }
    return ExternalSongSource(
      videoId: video,
      cid: cid,
      page: page,
      partTitle: (map['partTitle'] as String).clipHistoryText(512),
      mainTitle: (map['title'] as String).clipHistoryText(512),
      ownerName: (map['owner'] as String).clipHistoryText(256),
      ownerMid: map['mid'] as int,
      durationSeconds: map['duration'] as int,
      quality: map['quality'] as int,
    );
  }

  ExternalSongSource get compact => ExternalSongSource.fromMap(toMap());
}

extension HistoryTextLimit on String {
  String clipHistoryText(int limit) =>
      length <= limit ? this : substring(0, limit);
}

/// Only history replays need lazy source refresh. Ordinary songs use the
/// existing preparation path unchanged.
abstract interface class DeferredPlaybackSong {
  String get downloadIdentity;
  Future<void> preparePlayback();
  void invalidatePreparation();
}
