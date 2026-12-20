import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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
  reordered
}

/// A real loopback origin shared by the native Windows and isolate suites.
/// Block the primary after a prefix. A completed tail must not grow .part.
Future<void> checkVideoRanges(RangeCase scenario, {bool native = false}) async {
  const prefix = 64 * 1024 + 17;
  final multi = scenario == RangeCase.reordered;
  final total = (multi ? 10 : 4) * mediaMiB + 111;
  final boundary = prefix + (multi ? 3 : 2) * mediaMiB;
  final block = (multi ? 2 : 1) * mediaMiB;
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
    final wave = op.accelerate(count, probe: !multi);
    await helpers.future.timeout(timeout);
    if (scenario == RangeCase.cancelled) op.revoke();
    if (scenario == RangeCase.success || multi) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(await part.length(), prefix);
    signal(primary);
    final won = scenario == RangeCase.success || multi;
    expect(await wave.timeout(timeout), won ? block * count : 0);
    final completed = await result.timeout(timeout);
    expect(completed.status, MediaIoWorkerAttemptStatus.finished,
        reason: completed.errorMessage);
    expect(resumed, won ? [boundary + count * block] : isEmpty);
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
