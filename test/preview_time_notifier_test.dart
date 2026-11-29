import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/services/preview_time_notifier.dart';

void main() {
  late PreviewTimeNotifier time;

  setUp(() {
    time = PreviewTimeNotifier();
    addTearDown(time.dispose);
  });

  void sample(int milliseconds,
          {String? item = 'a', bool loaded = true, int duration = 314000}) =>
      time.sample(
        itemId: item,
        loaded: loaded,
        position: Duration(milliseconds: milliseconds),
        duration: Duration(milliseconds: duration),
      );

  test('idle and title time use a fixed label or a nonnegative position', () {
    expect(time.value.label, '未播放歌曲');
    sample(-2000);
    expect(time.value.label, '00:00/05:14');
    sample(74120);
    expect(time.value.label, '01:14/05:14');
    sample(99000, item: null);
    expect(time.value.label, '未播放歌曲');
  });

  test('33ms samples notify only when displayed seconds change', () {
    var notifications = 0;
    time.addListener(() => notifications++);
    sample(0);
    final firstValue = time.value;
    for (var ms = 0; ms < 1000; ms += 33) {
      sample(ms);
      expect(identical(time.value, firstValue), isTrue);
    }
    expect(notifications, 1);
    sample(1000);
    expect(notifications, 2);
    for (var i = 0; i < 100; i++) {
      sample(1000); // Paused or buffered: do not extrapolate.
    }
    expect(notifications, 2);
  });

  test('preparing a new item discards old duration and position', () {
    sample(70000);
    sample(70000, item: 'b', loaded: false);
    expect(time.value.itemId, 'b');
    expect(time.value.label, '00:00/--:--');
    sample(2000, item: 'b', duration: 100000);
    expect(time.value.label, '00:02/01:40');
    sample(0, item: 'b', duration: 100000); // Replay.
    expect(time.value.label, '00:00/01:40');
  });

  test('unknown duration and hour-long media fit the same display contract',
      () {
    sample(74000, duration: 0);
    expect(time.value.label, '01:14/--:--');
    sample(74000, duration: 4000000);
    expect(time.value.label, '00:01:14/01:06:40');
    sample(3600000, duration: 0);
    expect(time.value.label, '01:00:00/--:--');
  });
}
