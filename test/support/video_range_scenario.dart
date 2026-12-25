import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/services/playback_asset_cache.dart';
import 'package:kirakara_app/services/playback_media_io_worker.dart';
import 'package:kirakara_app/services/video_range_batch.dart';
import 'package:kirakara_app/services/windows_native_media_io.dart';

enum RangeCase {
  success,
  late,
  short,
  changed,
  ignored,
  throttled,
  expired,
  cancelled,
  reordered,
  tail
}

/// One current video and three queued videos, all on the same slow origin.
Future<void> checkConcurrentVideoRanges({bool native = false}) async {
  final dir = await Directory.systemTemp.createTemp('kirakara-concurrent-');
  final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final cache = PlaybackAssetCache(
    baseUrl: 'http://127.0.0.1:${origin.port}/',
    cacheDir: dir,
    enableNativeMediaIo: native,
    maxAutomaticRetries: 0,
  );
  const total = 20 * mediaMiB;
  final songs = List.generate(
      4,
      (i) => Song(
            id: '$i',
            title: 'video $i',
            category: 'test',
            duration: const Duration(seconds: 2),
            assets: [
              MediaAsset(
                  id: 'video-$i',
                  uri: Uri.parse('/$i.mp4'),
                  type: MediaAssetType.video),
            ],
          ));
  final helpers = List.filled(songs.length, 0);
  final full = Completer<void>();
  final chunk = Uint8List(128 * 1024);
  Future<void> serve(HttpRequest request) async {
    final i = int.parse(request.uri.pathSegments.single.split('.').first);
    final range = request.headers.value('range')?.substring(6).split('-');
    final start = range == null ? 0 : int.parse(range.first);
    final helper = range != null && range.last.isNotEmpty;
    final end = helper ? int.parse(range.last) + 1 : total;
    printOnFailure('$i: $start-$end helper=$helper');
    final res = request.response;
    res.headers.set('etag', '"video-$i"');
    res.contentLength = end - start;
    if (range != null) {
      res.statusCode = 206;
      res.headers.set('content-range', 'bytes $start-${end - 1}/$total');
    }
    try {
      // The first two waves borrow 1 and 2 lanes. Hold the third wave
      // until every video has 3 simultaneous helpers beside its primary.
      if (helper && ++helpers[i] > 3) {
        if (!full.isCompleted && helpers.every((n) => n >= 6)) full.complete();
        await full.future.timeout(const Duration(seconds: 5), onTimeout: () {});
      }
      for (var pos = start; pos < end; pos += chunk.length) {
        if (!helper && !full.isCompleted && pos > start) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        res.add(Uint8List.sublistView(
            chunk, 0, (end - pos).clamp(0, chunk.length)));
        await res.flush();
      }
    } on IOException {
      // The primary is replaced when a window has been merged.
    } finally {
      try {
        await res.close();
      } on IOException {
        // The client can also disconnect before close completes.
      }
    }
  }

  final pending = <Future<void>>[];
  origin.listen((req) => pending.add(serve(req)));
  try {
    for (var i = 0; i < songs.length; i++) {
      cache.setSongPriority(songs[i].id, i);
    }
    await Future.wait(songs.map(cache.cacheQueuedSong))
        .timeout(const Duration(seconds: 25));
    expect(helpers, everyElement(greaterThanOrEqualTo(6)));
    expect(cache.ioDiagnostics.peakActiveConnections, 16);
    expect(cache.ioDiagnostics.activeConnections, 0);
    for (final song in songs) {
      expect(await File(song.assets.single.cachedPath!).length(), total);
    }
  } finally {
    if (!full.isCompleted) full.complete();
    cache.dispose();
    await origin.close(force: true);
    await Future.wait(pending);
    await dir.delete(recursive: true);
  }
}

/// A primary changes versions between a short read and the retry. Even if
/// the origin wrongly responds with 206, no prefix from v1 may survive.
Future<void> checkVideoReplacement({bool native = false}) async {
  final dir = await Directory.systemTemp.createTemp('kirakara-version-');
  final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final url = 'http://127.0.0.1:${origin.port}/v.mp4';
  final cache = PlaybackAssetCache(
      baseUrl: url,
      cacheDir: dir,
      enableNativeMediaIo: native,
      retryDelay: Duration.zero);
  final asset =
      MediaAsset(id: 'v', type: MediaAssetType.video, uri: Uri.parse(url));
  final song =
      Song(id: '1', title: 'test', category: 'fixture', assets: [asset]);
  final requestRanges = <String?>[];
  const total = 2 * mediaMiB;
  origin.listen((req) async {
    final range = req.headers.value('range');
    requestRanges.add(range);
    final res = req.response;
    if (requestRanges.length == 1) {
      res.headers.set('etag', '"v1"');
      res.contentLength = total;
      final socket = await res.detachSocket();
      socket.add(Uint8List(mediaMiB));
      await socket.flush();
      await socket.close();
      return;
    }
    res.headers.set('etag', '"v2"');
    var start = 0;
    if (range != null) {
      expect(req.headers.value('if-range'), '"v1"');
      start = int.parse(range.substring(6, range.length - 1));
      res.statusCode = 206;
      res.headers.set('content-range', 'bytes $start-${total - 1}/$total');
    }
    res.contentLength = total - start;
    res.add(Uint8List(total - start)..fillRange(0, total - start, 42));
    try {
      await res.close();
    } on IOException {
      // The mismatched continuation can be rejected before its last byte.
    }
  });
  try {
    await cache.ensureSongAssets(song).timeout(const Duration(seconds: 10));
    expect(requestRanges, [null, startsWith('bytes='), null]);
    final data = await File(asset.cachedPath!).readAsBytes();
    expect(data.length, total);
    expect(data.every((b) => b == 42), isTrue);
  } finally {
    cache.dispose();
    await origin.close(force: true);
    await dir.delete(recursive: true);
  }
}

/// A real loopback origin shared by the native Windows and isolate suites.
/// Block the primary after a prefix. A completed tail must not grow .part.
Future<void> checkVideoRanges(RangeCase scenario, {bool native = false}) async {
  const prefix = 64 * 1024 + 17;
  final tail = scenario == RangeCase.tail;
  final multi = scenario == RangeCase.reordered || tail;
  final total = tail ? prefix + 1280 * 1024 : (multi ? 10 : 4) * mediaMiB + 111;
  final boundary = prefix + (tail ? 512 * 1024 : (multi ? 3 : 2) * mediaMiB);
  final block = tail ? 256 * 1024 : (multi ? 2 : 1) * mediaMiB;
  final count = multi ? 3 : 1;
  final data = Uint8List(total);
  for (var i = 0; i < total; i++) {
    data[i] = (i + i ~/ 1021) & 255;
  }
  final dir = await Directory.systemTemp.createTemp('kirakara-wave-');
  final path = '${dir.path}/file.mp4';
  final part = File('$path.part');
  final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final primary = Completer<void>();
  final helpers = Completer<void>();
  final release = Completer<void>();
  final resumed = <int>[];
  var served = 0;
  final pending = <Future<void>>[];
  void signal(Completer<void> c) {
    if (!c.isCompleted) c.complete();
  }

  Future<void> serve(HttpRequest request) async {
    final range = request.headers.value('range');
    final response = request.response;
    final h = response.headers;
    h.set('etag', '"v1"');
    expect(request.headers.value('accept-encoding'), 'identity');
    expect(request.headers.value('x-media-test'), 'carried');
    try {
      if (range == null) {
        h.contentLength = total;
        response.add(Uint8List.sublistView(data, 0, prefix));
        await response.flush();
        await primary.future;
        response.add(Uint8List.sublistView(data, prefix));
      } else {
        expect(request.headers.value('if-range'), '"v1"');
        final nums = range.substring(6).split('-');
        final start = int.parse(nums.first);
        final end = nums.last.isEmpty ? total : int.parse(nums.last) + 1;
        if (nums.last.isNotEmpty &&
            (scenario == RangeCase.throttled ||
                scenario == RangeCase.expired)) {
          response.statusCode = scenario == RangeCase.throttled ? 429 : 403;
          h.contentLength = 0;
          signal(helpers);
        } else if (nums.last.isNotEmpty && scenario == RangeCase.ignored) {
          h.contentLength = total;
          signal(helpers);
          response.add(data);
        } else {
          response.statusCode = 206;
          h.set('content-range', 'bytes $start-${end - 1}/$total');
          if (scenario == RangeCase.changed) h.set('etag', '"v2"');
          h.contentLength = end - start;
          if (nums.last.isEmpty) {
            resumed.add(start);
          } else {
            expect(end - start, block);
            expect(start,
                inInclusiveRange(boundary, boundary + (count - 1) * block));
            if (multi && start == boundary) {
              await Future<void>.delayed(const Duration(milliseconds: 90));
            }
            if (scenario == RangeCase.short ||
                scenario == RangeCase.late ||
                scenario == RangeCase.cancelled) {
              response.add(Uint8List.sublistView(data, start, start + 303));
              await response.flush();
              signal(helpers);
              if (scenario != RangeCase.short) await release.future;
              return;
            }
          }
          response.add(Uint8List.sublistView(data, start, end));
          await response.flush();
          if (nums.last.isNotEmpty && ++served == count) signal(helpers);
        }
      }
    } on IOException {
      // The winner closes the other HTTP stream.
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  origin.listen((req) => pending.add(serve(req)));
  final available = Completer<void>();
  void progress(MediaIoWorkerProgress p) {
    if (p.persistedBytes >= prefix) signal(available);
  }

  final worker = PlaybackMediaIoWorker();
  final backend = WindowsNativeMediaIo();
  const timeout = Duration(seconds: 8);
  try {
    final url = 'http://127.0.0.1:${origin.port}/video';
    const headers = {'x-media-test': 'carried'};
    final VideoRangeTransfer op;
    final Future<MediaIoWorkerAttemptResult> result;
    if (native) {
      final task = (await backend.startDownload(
          url: url,
          localPath: path,
          headers: headers,
          readyBytes: prefix,
          isVideo: true,
          onProgress: progress))!;
      op = task;
      result = task.result;
    } else {
      final task = await worker.startDownload(
          url: url,
          localPath: path,
          headers: headers,
          readyBytes: prefix,
          isVideo: true,
          onProgress: progress);
      op = task;
      result = task.result;
    }
    await available.future.timeout(timeout);
    final plan = VideoRangePlan.plan(total - prefix, count, probe: !multi);
    final wave = op.accelerate(plan);
    await helpers.future.timeout(timeout);
    if (scenario == RangeCase.cancelled) op.revoke();
    final rejected = const {
      RangeCase.changed,
      RangeCase.ignored,
      RangeCase.throttled,
      RangeCase.expired
    }.contains(scenario);
    if (rejected) {
      expect(await wave.timeout(timeout), rangeRejected);
    } else if (scenario == RangeCase.success || multi) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await part.length(), prefix);
    signal(primary);
    final won = scenario == RangeCase.success || multi;
    if (!rejected) expect(await wave.timeout(timeout), won ? block * count : 0);
    final completed = await result.timeout(timeout);
    expect(completed.status, MediaIoWorkerAttemptStatus.finished,
        reason: completed.errorMessage);
    expect(resumed, won && !tail ? [boundary + count * block] : isEmpty);
    final bytes = await part.readAsBytes();
    expect(bytes.length, total);
    for (var i = 0; i < total; i++) {
      if (bytes[i] != data[i]) fail('First bad byte at $i');
    }
  } finally {
    signal(primary);
    signal(release);
    backend.dispose();
    await worker.dispose();
    await origin.close(force: true);
    await Future.wait(pending);
    await dir.delete(recursive: true);
  }
}
