import 'playback_asset_cache.dart';

/// Samples the current item's wait on the existing Show poll. No timers,
/// playback commands or Flutter rebuilds. A null rate clears the audience HUD.
class BufferingHud {
  BufferingHud(this._publish);

  final void Function(int?) _publish;
  String? _itemId;
  int? _stallSince;
  int? _rate;
  int _nextRateAt = 0;

  void clear() {
    _itemId = null;
    _stallSince = null;
    if (_rate == null) return;
    _rate = null;
    _publish(null);
  }

  void update({
    required String itemId,
    required int nowMs,
    required bool preparing,
    required BufferingDownload? download,
  }) {
    if (_itemId != itemId) {
      clear();
      _itemId = itemId;
    }
    if (download == null) {
      clear();
      return;
    }
    if (!preparing && _rate == null) {
      _stallSince ??= nowMs;
      if (nowMs - _stallSince! < 500 || !download.waitingForBytes) return;
    }
    // Once visible, keep the tile through bursts of newly arrived data until
    // Show resumes, the download finishes, or the current item changes.
    if (_rate != null && nowMs < _nextRateAt) return;
    _nextRateAt = nowMs + 1000;
    if (_rate == download.bytesPerSecond) return;
    _rate = download.bytesPerSecond;
    _publish(_rate);
  }
}
