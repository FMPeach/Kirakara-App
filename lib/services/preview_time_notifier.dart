import 'package:flutter/foundation.dart';

@immutable
class PreviewTimeValue {
  const PreviewTimeValue({
    this.itemId,
    this.elapsedSeconds = 0,
    this.durationSeconds,
  });

  final String? itemId;
  final int elapsedSeconds;
  final int? durationSeconds;

  String get label {
    if (itemId == null) return '未播放歌曲';
    final hours = elapsedSeconds >= 3600 || (durationSeconds ?? 0) >= 3600;
    final elapsed = _format(elapsedSeconds, hours);
    final total =
        durationSeconds == null ? '--:--' : _format(durationSeconds!, hours);
    return '$elapsed/$total';
  }

  static String _format(int seconds, bool hours) {
    String two(int value) => value.toString().padLeft(2, '0');
    final minutes = hours ? (seconds ~/ 60) % 60 : seconds ~/ 60;
    return '${hours ? '${two(seconds ~/ 3600)}:' : ''}'
        '${two(minutes)}:${two(seconds % 60)}';
  }
}

/// Consumes existing engine samples. It owns no timer or playback clock.
class PreviewTimeNotifier extends ValueNotifier<PreviewTimeValue> {
  PreviewTimeNotifier() : super(const PreviewTimeValue());

  void sample({
    required String? itemId,
    required bool loaded,
    required Duration position,
    required Duration duration,
  }) {
    final ready = itemId != null && loaded;
    final elapsed = ready && position > Duration.zero ? position.inSeconds : 0;
    final total = ready && duration > Duration.zero ? duration.inSeconds : null;
    // Compare before allocating: normal 33ms samples usually stay in one second.
    if (value.itemId == itemId &&
        value.elapsedSeconds == elapsed &&
        value.durationSeconds == total) {
      return;
    }
    value = PreviewTimeValue(
      itemId: itemId,
      elapsedSeconds: elapsed,
      durationSeconds: total,
    );
  }
}
