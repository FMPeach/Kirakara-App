import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/services/playback_asset_cache.dart';
import 'package:kirakara_app/services/playback_media_io_worker.dart';
import 'package:kirakara_app/services/video_range_batch.dart';

void main() {
  test('automatic download lends spare slots in steps to a slow video',
      () async {
    final run = await _limitedVideo(0);
    expect(run.helpers.first, mediaMiB);
    expect(run.helpers.skip(1), contains(2 * mediaMiB));
    expect(run.peak, inInclusiveRange(2, 4));
  });

  test('sufficient bandwidth leaves the video on a single request', () async {
    final run = await _limitedVideo(0, sufficient: true);
    expect(run.helpers, isEmpty);
    expect(run.peak, 1);
  });

  test('the current growing file can signal starvation without HTTP reads',
      () async {
    final run = await _limitedVideo(0, sufficient: true, stalled: true);
    expect(run.helpers, isNotEmpty);
    expect(run.peak, inInclusiveRange(2, 4));
  });

  test('a transient helper failure is retried after cooling down', () async {
    final run = await _limitedVideo(0, missFirst: true);
    expect(run.helpers.length, greaterThan(1));
    expect(run.peak, inInclusiveRange(2, 4));
  });

  test('tail windows keep useful chunks and never oversubscribe lanes', () {
    expect(VideoRangePlan.maxHelpers(768 * 1024 - 1), 0);
    expect(VideoRangePlan.plan(9 * mediaMiB - 1, 3, probe: false).gap,
        lessThanOrEqualTo(3 * mediaMiB));
    for (var left = 768 * 1024; left < 10 * mediaMiB; left += 10111) {
      final lanes = VideoRangePlan.maxHelpers(left);
      expect(lanes, inInclusiveRange(1, 3));
      final plan = VideoRangePlan.plan(left, lanes, probe: false);
      expect(plan.length, inInclusiveRange(256 * 1024, 2 * mediaMiB));
      expect(plan.gap, inInclusiveRange(512 * 1024, 3 * mediaMiB));
      expect(plan.gap + lanes * plan.length, left.clamp(0, 9 * mediaMiB));
    }
  });

  test('a decoder tail read reclaims a helper without a fifth request',
      () async {
    final run = await _limitedVideo(0, tail: true);
    expect(run.peak, 4);
  });

  if (const bool.fromEnvironment('RANGE_BENCH')) {
    for (final cap in [1, 2, 4]) {
      test('compare fixed $cap connections', () async {
        await _limitedVideo(cap);
      });
    }
  }
}

/// Same loopback source and write path. cap=0 exercises the production policy.
Future<({List<int> helpers, int peak})> _limitedVideo(int cap,
    {bool sufficient = false,
    bool tail = false,
    bool stalled = false,
    bool missFirst = false}) async {
  final dir = await Directory.systemTemp.createTemp('kirakara-budget-');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final url = 'http://127.0.0.1:${server.port}/song.mp4';
  final total = (missFirst
              ? 36
              : sufficient
                  ? 8
                  : 26) *
          mediaMiB +
      271;
  const step = 192 * 1024;
  final bytes = Uint8List(step);
  for (var i = 0; i < step; i++) {
    bytes[i] = (i + i ~/ 997) & 255;
  }
  final helpers = <int>[];
  int? missedAt;
  final full = Completer<void>();
  var upstreamTail = 0;
  var active = 0, peak = 0, wire = 0, headMs = -1;
  final watch = Stopwatch();
  Future<void> serve(HttpRequest request) async {
    final res = request.response;
    final range = request.headers.value('range');
    final parts = range?.substring(6).split('-');
    final start = parts == null ? 0 : int.parse(parts.first);
    final end =
        parts == null || parts.last.isEmpty ? total : int.parse(parts.last) + 1;
    if (tail && start == total - 1024) upstreamTail++;
    if (range != null) {
      res.statusCode = 206;
      res.headers.set('content-range', 'bytes $start-${end - 1}/$total');
      if (parts!.last.isNotEmpty) {
        helpers.add(end - start);
        if (missFirst && missedAt == null) {
          missedAt = watch.elapsedMilliseconds;
          res.statusCode = 503;
          res.contentLength = 0;
          await res.close();
          return;
        }
        if (missedAt != null) {
          expect(watch.elapsedMilliseconds - missedAt!,
              greaterThanOrEqualTo(5000));
        }
      }
    }
    res.headers.set('etag', '"fixed"');
    res.contentLength = end - start;
    // HttpResponse.done can outlive a disconnected peer. Count on-wire
    // transfers by observing the peer socket until FIN or the last byte.
    res.persistentConnection = false;
    final socket = await res.detachSocket();
    active++;
    if (active > peak) peak = active;
    if (active == 4 && !full.isCompleted) full.complete();
    var ended = false;
    void finish() {
      if (!ended) {
        ended = true;
        active--;
      }
    }

    socket.listen((_) {}, onError: (Object _) => finish(), onDone: finish);
    unawaited(socket.done
        .then<void>((_) => finish(), onError: (Object _) => finish()));
    try {
      for (var pos = start; pos < end && !ended;) {
        await Future<void>.delayed(const Duration(milliseconds: 45));
        if (ended) break;
        var remaining = (end - pos).clamp(0, step);
        while (remaining > 0) {
          final offset = pos % step;
          final count = remaining.clamp(0, step - offset);
          socket.add(Uint8List.sublistView(bytes, offset, offset + count));
          remaining -= count;
          pos += count;
          wire += count;
        }
        await socket.flush();
      }
    } on IOException {
      // The old primary is closed at a validated range boundary.
    } finally {
      finish();
      try {
        await socket.close();
      } catch (_) {}
    }
  }

  final pending = <Future<void>>[];
  server.listen((req) => pending.add(serve(req)));
  final cache = PlaybackAssetCache(
      baseUrl: url, cacheDir: dir, enableNativeMediaIo: false);
  final worker = PlaybackMediaIoWorker();
  final asset =
      MediaAsset(id: 'video', uri: Uri.parse(url), type: MediaAssetType.video);
  final song = Song(
      id: '1',
      title: 'fixture',
      category: 'test',
      assets: [asset],
      duration: Duration(seconds: sufficient ? 180 : 4));
  var path = cache.cachePathForAsset(asset);
  watch.start();
  final reader = Timer.periodic(const Duration(milliseconds: 30), (_) {
    if (headMs != -1) return;
    try {
      if (File('$path.part').lengthSync() >= 512 * 1024) {
        headMs = watch.elapsedMilliseconds;
      }
    } on FileSystemException {
      // The download starts asynchronously; .part may not exist yet.
    }
  });
  try {
    if (cap == 0) {
      if (stalled) cache.noteVideoBuffering(song.id);
      if (tail) {
        final client = HttpClient();
        try {
          await cache.ensurePlaybackAssets(song);
          final local = Uri.parse(cache.playbackPathFor(asset)!);
          final head = await (await client.headUrl(local)).close();
          expect(head.contentLength, total);
          await head.drain<void>();
          expect(upstreamTail, 0);
          await full.future.timeout(const Duration(seconds: 10));
          final req = await client.getUrl(local);
          req.headers.set('range', 'bytes=${total - 1024}-');
          final response =
              await req.close().timeout(const Duration(seconds: 3));
          expect(response.statusCode, 206);
          final read =
              await response.fold<int>(0, (sum, chunk) => sum + chunk.length);
          expect(read, 1024);
          expect(upstreamTail, 1);
        } finally {
          client.close(force: true);
        }
      }
      await cache.ensureSongAssets(song);
      path = asset.cachedPath!;
      expect(cache.ioDiagnostics.peakActiveConnections, lessThanOrEqualTo(4));
      expect(cache.ioDiagnostics.activeConnections, 0);
    } else {
      MediaIoWorkerDownload? task;
      bool busy = false;
      task = await worker.startDownload(
          url: url,
          localPath: path,
          headers: const {},
          readyBytes: 512 * 1024,
          isVideo: true,
          onProgress: (p) {
            if (cap == 1 ||
                busy ||
                !p.available ||
                p.downloadedBytes >= total - 4 * mediaMiB) {
              return;
            }
            busy = true;
            final plan = VideoRangePlan.plan(total - p.downloadedBytes, cap - 1,
                probe: false);
            unawaited(task!.accelerate(plan).whenComplete(() {
              busy = false;
            }));
          });
      final result = await task.result;
      expect(result.status, MediaIoWorkerAttemptStatus.finished);
      path = '$path.part';
    }
    watch.stop();
    final file = File(path);
    expect(file.lengthSync(), total);
    final mode = cap == 0 ? 'automatic' : '$cap';
    printOnFailure(
        'video $mode: ${watch.elapsedMilliseconds} ms peak=$peak helpers=$helpers');
    if (const bool.fromEnvironment('RANGE_BENCH')) {
      // ignore: avoid_print
      print(
          'video $mode sufficient=$sufficient: ${watch.elapsedMilliseconds} ms, 512KiB=${headMs}ms, peak=$peak, extra=${wire - total}, helpers=$helpers');
    }
    var pos = 0;
    await for (final chunk in file.openRead()) {
      for (final b in chunk) {
        if (b != bytes[pos % step]) fail('wrong byte at $pos');
        ++pos;
      }
    }
    return (helpers: helpers, peak: peak);
  } finally {
    reader.cancel();
    cache.dispose();
    await worker.dispose();
    await server.close(force: true);
    await Future.wait(pending);
    if (dir.existsSync()) await dir.delete(recursive: true);
  }
}
