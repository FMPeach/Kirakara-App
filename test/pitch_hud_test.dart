import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/services/playback_service.dart';
import 'package:kirakara_app/services/queue_service.dart';

void main() {
  test('pitch action codes extend the existing Host action mapping', () {
    expect(PlaybackAction.values.map((action) => action.hostCode),
        List.generate(11, (index) => index));
    expect(PlaybackAction.pitchUp.hostCode, 9);
    expect(PlaybackAction.pitchDown.hostCode, 10);
  });

  group('pitch HUD requests', () {
    const song = Song(id: 'pitch', title: 'Pitch', category: '', assets: []);
    late QueueService queue;
    late PlaybackService playback;
    late List<PlaybackAction> actions;

    setUp(() {
      queue = QueueService();
      playback = PlaybackService(queueService: queue)..setCurrentSong(song);
      actions = [];
      var sequence = 0;
      playback.addListener(() {
        final event = playback.actionEvent;
        if (event != null && event.sequence > sequence) {
          sequence = event.sequence;
          actions.add(event.action);
        }
      });
    });

    tearDown(() {
      playback.dispose();
      queue.dispose();
    });

    test('uses operation direction while crossing negative and positive keys',
        () {
      playback.setKey(-2);
      actions.clear();
      playback.transposeBy(1);
      expect(playback.state.key, -1);
      expect(actions, [PlaybackAction.pitchUp]);
      playback.setKey(2);
      actions.clear();
      playback.transposeBy(-1);
      expect(playback.state.key, 1);
      expect(actions, [PlaybackAction.pitchDown]);
    });

    test('each endpoint tap still emits its requested direction', () {
      playback.setKey(6);
      actions.clear();
      for (var i = 0; i < 8; ++i) {
        playback.transposeBy(1);
      }
      expect(playback.state.key, 6);
      expect(actions, List.filled(8, PlaybackAction.pitchUp));
      playback.setKey(-6);
      actions.clear();
      for (var i = 0; i < 8; ++i) {
        playback.transposeBy(-1);
      }
      expect(playback.state.key, -6);
      expect(actions, List.filled(8, PlaybackAction.pitchDown));
    });

    test('absolute requests preserve direction before audio clamping', () {
      playback.setKey(100);
      playback.setKey(100);
      expect(playback.state.key, 6);
      playback.setKey(-100);
      playback.setKey(-100);
      expect(playback.state.key, -6);
      expect(actions, [
        PlaybackAction.pitchUp,
        PlaybackAction.pitchUp,
        PlaybackAction.pitchDown,
        PlaybackAction.pitchDown,
      ]);
    });

    test('zero delta and identical absolute targets have no direction', () {
      playback.setKey(2);
      actions.clear();
      playback.transposeBy(0);
      playback.setKey(2);
      expect(actions, isEmpty);
    });

    test('automatic and direct song changes reset key without pitch actions',
        () {
      playback.setKey(4);
      actions.clear();
      queue.addSong(song);
      playback.next();
      expect(playback.state.key, 0);
      expect(actions, isEmpty);
      playback.setKey(-3);
      actions.clear();
      playback.setCurrentSong(song);
      expect(playback.state.key, 0);
      expect(actions, isEmpty);
      playback.setKey(2);
      actions.clear();
      playback.next();
      expect(playback.state.key, 0);
      expect(actions, isEmpty);
    });

    test('manual skip keeps its own indicator instead of a reset direction',
        () {
      playback.setKey(3);
      actions.clear();
      queue.addSong(song);
      playback.next(requestedByUser: true);
      expect(playback.state.key, 0);
      expect(actions, [PlaybackAction.skip]);
    });

    test('pause and replay preserve key without repeating pitch actions', () {
      playback.setKey(2);
      actions.clear();
      playback.pause();
      playback.play();
      playback.replay();
      playback.refreshUpNext();
      expect(playback.state.key, 2);
      expect(actions,
          [PlaybackAction.pause, PlaybackAction.play, PlaybackAction.replay]);
    });
  });
}
