import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/services/playback_media_io_worker.dart';

void main() {
  test(
      Platform.isWindows
          ? 'worker Range completes before Windows releases .part for promotion'
          : 'open worker Range follows the file handle across .part promotion',
      () async {
    const timeout = Duration(seconds: 5);
    final dir = await Directory.systemTemp.createTemp('kirakara_worker_range_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}video.mp4';
    const prefix = 64 * 1024;
    const total = prefix + 4;
    final part = await File('$path.part')
        .writeAsBytes(List.generate(prefix, (i) => i % 251));
    final served = Completer<MediaIoWorkerServerMetrics>();
    final worker = PlaybackMediaIoWorker(onServerMetrics: served.complete);
    addTearDown(worker.dispose);
    final port = await worker.ensureServer();
    await worker.registerStreamAsset(
      token: 'video',
      localPath: path,
      url: 'https://example.test/video.mp4',
      headers: const {},
    );
    worker.updateStreamAssetState(
      localPath: path,
      totalLength: total,
      persistedBytes: prefix,
      producerActive: true,
    );

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request =
        await client.getUrl(Uri.http('127.0.0.1:$port', '/cache/video'));
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=1-${total - 2}');
    final response = await request
        .close()
        .timeout(timeout, onTimeout: () => fail('no Range response headers'));
    expect(response.statusCode, HttpStatus.partialContent);
    expect(response.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 1-${total - 2}/$total');
    final chunks = StreamIterator(response);
    addTearDown(chunks.cancel);
    final received = <int>[];
    expect(
        await chunks.moveNext().timeout(timeout,
            onTimeout: () => fail('no prefix before promotion')),
        isTrue);
    received.addAll(chunks.current);
    expect(received.first, 1);

    // On POSIX, remove the old name before any more bytes can be read. A
    // reader polling File.length() instead of the open handle must fail.
    // Windows locks the name while it is open, so promote after the response.
    final writer = Platform.isWindows ? part : await part.rename(path);
    if (!Platform.isWindows) expect(await part.exists(), isFalse);
    await writer.writeAsBytes([4, 5, 6, 7], mode: FileMode.append);
    worker.updateStreamAssetState(
      localPath: path,
      totalLength: total,
      persistedBytes: total,
      producerActive: false,
    );
    while (await chunks.moveNext().timeout(timeout)) {
      received.addAll(chunks.current);
    }
    expect(received, [
      ...List.generate(prefix - 1, (i) => (i + 1) % 251),
      4,
      5,
      6,
    ]);
    expect((await served.future.timeout(timeout)).progressiveBytes, total - 2);
    if (Platform.isWindows) await part.rename(path);
    expect(await File(path).length(), total);
  });

  test('Dart worker cancels and resumes a partial response with Range',
      () async {
    const prefixBytes = 64 * 1024;
    const totalBytes = prefixBytes * 2;
    final releaseFirst = Completer<void>();
    final ranges = <String?>[];
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final originSubscription = origin.listen((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      if (range == null) {
        request.response.headers.contentLength = totalBytes;
        request.response.add(List<int>.filled(prefixBytes, 1));
        await request.response.flush();
        await releaseFirst.future;
        try {
          request.response.add(List<int>.filled(prefixBytes, 2));
          await request.response.close();
        } catch (_) {}
        return;
      }
      expect(range, 'bytes=$prefixBytes-');
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.contentLength = prefixBytes;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $prefixBytes-${totalBytes - 1}/$totalBytes',
      );
      request.response.add(List<int>.filled(prefixBytes, 2));
      await request.response.close();
    });
    final cacheDir =
        await Directory.systemTemp.createTemp('kirakara_worker_resume_test_');
    final localPath = '${cacheDir.path}${Platform.pathSeparator}video.mp4';
    final worker = PlaybackMediaIoWorker();
    try {
      final available = Completer<void>();
      final first = await worker.startDownload(
        url: 'http://${origin.address.address}:${origin.port}/video.mp4',
        localPath: localPath,
        headers: const {},
        readyBytes: prefixBytes,
        isVideo: true,
        onProgress: (progress) {
          if (progress.available && !available.isCompleted) {
            available.complete();
          }
        },
      );
      await available.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('worker did not publish the persisted prefix'),
      );
      first.cancel();
      final firstResult = await first.result.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('worker cancellation did not finish'),
      );
      expect(firstResult.status, MediaIoWorkerAttemptStatus.preempted);

      releaseFirst.complete();
      final second = await worker.startDownload(
        url: 'http://${origin.address.address}:${origin.port}/video.mp4',
        localPath: localPath,
        headers: const {},
        readyBytes: prefixBytes,
        isVideo: true,
        onProgress: (_) {},
      );
      final secondResult = await second.result.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('worker Range continuation did not finish'),
      );
      expect(secondResult.status, MediaIoWorkerAttemptStatus.finished);
      final bytes = await File('$localPath.part').readAsBytes();
      expect(bytes, hasLength(totalBytes));
      expect(bytes.take(prefixBytes), everyElement(1));
      expect(bytes.skip(prefixBytes), everyElement(2));
      expect(ranges, [null, 'bytes=$prefixBytes-']);
    } finally {
      if (!releaseFirst.isCompleted) releaseFirst.complete();
      await worker.dispose();
      await originSubscription.cancel();
      await origin.close(force: true);
      if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
    }
  });
}
