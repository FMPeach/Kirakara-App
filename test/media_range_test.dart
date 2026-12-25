import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kirakara_app/services/media_range.dart';
import 'package:kirakara_app/services/playback_media_io_worker.dart';

import 'support/video_range_scenario.dart';

void main() {
  test('worker concurrent video windows', () => checkConcurrentVideoRanges());
  test('worker restarts after an ETag change', () => checkVideoReplacement());
  for (final scenario in RangeCase.values) {
    test('worker Range: ${scenario.name}', () => checkVideoRanges(scenario));
  }

  test(
      'resume needs the exact suffix, identity encoding and a strong validator for 416',
      () {
    http.StreamedResponse reply(String range,
            {int? length, String? encoding}) =>
        http.StreamedResponse(
            const Stream.empty(), range.contains('*') ? 416 : 206,
            contentLength: length,
            headers: {
              'content-range': range,
              'etag': '"v"',
              if (encoding != null) 'content-encoding': encoding,
            });
    expect(mediaRangeLength(reply('bytes 4-8/9', length: 5), 4), 9);
    expect(mediaRangeLength(reply('bytes 4-8/9', length: 6), 4), isNull);
    expect(mediaRangeLength(reply('bytes 3-8/9'), 4), isNull);
    expect(mediaRangeLength(reply('bytes 4-7/9'), 4), isNull);
    expect(
        mediaIdentityEncoding(reply('bytes 4-8/9', encoding: 'gzip')), isFalse);
    expect(strongMediaTag('W/"v"'), isNull);
    expect(confirmedMediaEnd(reply('bytes */4'), 4, '"v"'), isTrue);
    expect(confirmedMediaEnd(reply('bytes */9'), 4, '"v"'), isFalse);
    expect(confirmedMediaEnd(reply('bytes */4'), 4, null), isFalse);
    expect(confirmedMediaEnd(reply('bytes */4'), 4, '"other"'), isFalse);
  });

  test('a non-empty partial file and 416 are not a completed video', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final dir = await Directory.systemTemp.createTemp('kirakara-range-');
    final worker = PlaybackMediaIoWorker();
    final path = '${dir.path}/video.mp4';
    final part = await File('$path.part').writeAsBytes([1, 2, 3]);
    origin.listen((request) async {
      request.response.statusCode = 416;
      request.response.headers.set('content-range', 'bytes */9');
      await request.response.close();
    });
    try {
      final task = await worker.startDownload(
          url: 'http://127.0.0.1:${origin.port}/video',
          localPath: path,
          headers: const {},
          readyBytes: 4,
          isVideo: true,
          onProgress: (_) {});
      final result = await task.result.timeout(const Duration(seconds: 5));
      expect(result.status, MediaIoWorkerAttemptStatus.failed);
      expect(await part.readAsBytes(), [1, 2, 3]);
    } finally {
      await worker.dispose();
      await origin.close(force: true);
      await dir.delete(recursive: true);
    }
  });
}
