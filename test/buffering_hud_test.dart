import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/services/buffering_hud.dart';
import 'package:kirakara_app/services/playback_asset_cache.dart';

void main() {
  const stalled = (bytesPerSecond: 0, waitingForBytes: true);
  const filling = (bytesPerSecond: 2048, waitingForBytes: false);
  late List<int?> events;
  late BufferingHud hud;
  setUp(() {
    events = [];
    hud = BufferingHud(events.add);
  });

  void sample(int ms, BufferingDownload? download,
      {String id = 'a', bool preparing = false}) {
    hud.update(itemId: id, nowMs: ms, preparing: preparing, download: download);
  }

  test('cold startup is immediate, including zero, but a warm slot is silent',
      () {
    sample(0, null, preparing: true);
    expect(events, isEmpty);
    sample(1, stalled, preparing: true);
    expect(events, [0]);
    sample(200, filling, preparing: true);
    sample(1001, filling, preparing: true);
    sample(2001, filling, preparing: true);
    hud.clear();
    hud.clear();
    expect(events, [0, 2048, null]);
  });

  test('500 ms continuous native hold, not accumulated drops or decoder lag',
      () {
    sample(0, stalled);
    sample(499, stalled);
    hud.clear();
    sample(500, stalled);
    sample(999, stalled);
    expect(events, isEmpty);
    sample(1000, stalled);
    expect(events, [0]);
    sample(1033, filling);
    sample(2000, filling);
    sample(3000, stalled);
    sample(3001, null);
    expect(events, [0, 2048, 0, null]);
    sample(4000, filling);
    sample(9000, filling);
    sample(9500, null);
    expect(events, [0, 2048, 0, null], reason: 'no pending read');
  });

  test('switch, pause and cancellation discard the old wait', () {
    sample(0, stalled);
    sample(450, stalled, id: 'b');
    sample(550, stalled, id: 'b');
    expect(events, isEmpty);
    sample(950, stalled, id: 'b');
    sample(960, null, id: 'c', preparing: true);
    sample(970, filling, id: 'd', preparing: true);
    hud.clear();
    sample(980, stalled, id: 'd');
    expect(events, [0, null, 2048, null]);
  });

  test('only an exhausted current Range, not a background download, counts',
      () async {
    const prefix = 64 * 1024;
    const timeout = Duration(seconds: 5);
    final release = Completer<void>();
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin.listen((request) async {
      request.response.contentLength = 2 * prefix;
      request.response.add(List<int>.filled(prefix, 1));
      await request.response.flush();
      await release.future;
      request.response.add(List<int>.filled(prefix, 2));
      await request.response.close();
    });
    final dir = await Directory.systemTemp.createTemp('kirakara_hud_');
    final cache = PlaybackAssetCache(
      baseUrl: 'http://127.0.0.1:${origin.port}',
      cacheDir: dir,
      videoReadyBytes: prefix,
      enableNativeMediaIo: false,
    );
    final client = HttpClient();
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      client.close(force: true);
      cache.dispose();
      await origin.close(force: true);
      await dir.delete(recursive: true);
    });
    Song song(String id) => Song(id: id, title: id, category: 'test', assets: [
          MediaAsset(
              id: id, type: MediaAssetType.video, uri: Uri.parse('/$id.mp4')),
        ]);
    final current = song('current');
    final next = song('next');
    BufferingDownload? status(Song s) =>
        cache.bufferingDownload(s, preparing: false);
    await cache.ensurePlaybackAssets(next).timeout(timeout);
    expect(status(current), isNull);
    await cache.ensurePlaybackAssets(current).timeout(timeout);
    expect(status(current)?.waitingForBytes, isFalse);
    final url = Uri.parse(cache.playbackPathFor(current.assets.single)!);
    final request = await client.getUrl(url);
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final response = await request.close().timeout(timeout);
    final read = response.fold<int>(0, (n, chunk) => n + chunk.length);
    final clock = Stopwatch()..start();
    while (
        status(current)?.waitingForBytes != true && clock.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(status(current)?.waitingForBytes, isTrue);
    expect(status(next)?.waitingForBytes, isFalse);
    sample(0, status(current));
    await Future<void>.delayed(const Duration(milliseconds: 510));
    sample(510, status(current));
    expect(events, [0]);
    release.complete();
    expect(await read.timeout(timeout), prefix * 2);
    await cache.ensureSongAssets(current).timeout(timeout);
    await cache.ensureSongAssets(next).timeout(timeout);
    expect(status(current), isNull);
    sample(550, status(current));
    expect(events, [0, null]);
  });
}
