import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kirakara_app/domain/external_song_source.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/services/played_history_service.dart';
import 'package:kirakara_app/services/playback_asset_cache.dart';
import 'package:kirakara_app/services/playback_download_scheduler.dart';
import 'package:kirakara_app/services/playback_service.dart';
import 'package:kirakara_app/services/playback_slot_manager.dart';
import 'package:kirakara_app/services/queue_service.dart';

const _native = Song(id: '10001', title: '曲库歌曲', category: 'J-POP', assets: []);

ExternalSongSource _source(int page) => ExternalSongSource(
      videoId: 'BV1test12345',
      cid: 700 + page,
      page: page,
      partTitle: 'P$page',
      mainTitle: '外链歌曲',
      ownerName: 'UP主',
      ownerMid: 123,
      durationSeconds: 120,
      quality: 80,
    );

Song _external(int page, {String token = 'expired-secret', bool dash = true}) {
  final source = _source(page);
  return Song(
    id: 'bili-${source.videoId}-${source.cid}',
    title: '外链 P$page',
    category: '外链',
    isExternal: true,
    externalSource: source,
    videoMasterClock: dash,
    assets: [
      MediaAsset(
        id: 'bili-video-$page',
        type: MediaAssetType.video,
        uri: Uri.parse('https://media.invalid/video.m4s?token=$token'),
        headers: const {'Cookie': 'private-cookie'},
      ),
      if (dash)
        MediaAsset(
          id: 'bili-audio-$page',
          type: MediaAssetType.vocal,
          uri: Uri.parse('https://media.invalid/audio.m4s?token=$token'),
        ),
    ],
  );
}

class _Room {
  _Room({int maxEntries = 200, http.Client? client}) {
    directory = Directory.systemTemp.createTempSync('kirakara_history_');
    queue = QueueService();
    playback = PlaybackService(queueService: queue);
    final httpClient = client ??
        MockClient((request) async {
          requests.add(request.url);
          return http.Response.bytes([1, 2, 3, 4], 200);
        });
    cache = PlaybackAssetCache(
      baseUrl: 'https://media.invalid',
      cacheDir: directory,
      httpClient: httpClient,
      mediaHttpClient: httpClient,
      maxAutomaticRetries: 0,
      videoReadyBytes: 2,
    );
    history = newHistory(maxEntries: maxEntries);
  }

  late final Directory directory;
  late final QueueService queue;
  late final PlaybackService playback;
  late final PlaybackAssetCache cache;
  late PlayedHistoryService history;
  final catalog = <String, Song>{_native.id: _native};
  final requests = <Uri>[];
  final resolvedParts = <ExternalSongSource>[];
  Future<Song> Function(ExternalSongSource)? resolve;

  PlayedHistoryService newHistory(
          {String session = 'test', int maxEntries = 200}) =>
      PlayedHistoryService(
        playbackService: playback,
        assetCache: cache,
        findCatalogSong: (id) => catalog[id],
        resolveExternalPart: (source) async {
          resolvedParts.add(source);
          return resolve == null
              ? _external(source.page, token: 'fresh-${resolvedParts.length}')
              : await resolve!(source);
        },
        sessionId: session,
        maxEntries: maxEntries,
        saveDelay: const Duration(hours: 1),
      );

  Future<void> leave(Song song, {bool manual = false}) async {
    playback.setCurrentSong(song);
    playback.markPlaybackStarted(playback.state.currentItem!.id);
    playback.next(requestedByUser: manual);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> close() async {
    history.dispose();
    playback.disposeService();
    queue.dispose();
    cache.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}

void main() {
  test('records actual departures only; replay retains one queue identity',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.history.ready;
    room.playback.setCurrentSong(_native);
    final firstId = room.playback.state.currentItem!.id;
    room.playback.markPlaybackStarted('late-from-old-item');
    room.playback.next();
    await Future<void>.delayed(Duration.zero);
    expect(room.history.entries, isEmpty);

    room.playback.setCurrentSong(_native);
    room.playback.markPlaybackStarted(room.playback.state.currentItem!.id);
    room.playback.pause();
    room.playback.play();
    room.playback.replay();
    room.playback.replay();
    room.playback.setKey(2);
    room.playback.toggleAudioTrack();
    room.playback.syncEnginePosition(const Duration(seconds: 4));
    expect(room.history.entries, isEmpty);
    room.playback.next(requestedByUser: true);
    expect(room.history.entries, isEmpty,
        reason: 'transition never waits for history');
    await Future<void>.delayed(Duration.zero);
    expect(room.history.entries, hasLength(1));
    expect(room.history.entries.single.queueItemId, isNot(firstId));
    expect(room.playback.state.currentItem, isNull);
    await room.leave(_native);
    expect(room.history.entries, hasLength(2));
    expect(room.history.entries.map((entry) => entry.queueItemId).toSet(),
        hasLength(2));
  });

  test(
      'preparation failures, automatic failure skip and pending deletion do not record',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.history.ready;
    final pending = room.queue.addSong(_native);
    room.queue.remove(pending.id);
    room.playback.setCurrentSong(_native);
    room.playback.markPlaybackStarted(room.playback.state.currentItem!.id);
    final failed = room.playback.state.currentItem!;
    room.playback.failCurrent('test failure after progress');
    await Future<void>.delayed(Duration.zero);
    expect(room.history.entries, isEmpty);
    room.queue.retry(failed.id);
    room.playback.next();
    room.playback.markPlaybackStarted(failed.id);
    room.playback.next();
    await Future<void>.delayed(Duration.zero);
    expect(room.history.entries.single.queueItemId, failed.id);
  });

  test(
      'records distinct repeated queue items and preserves next-song handoff order',
      () async {
    final room = _Room();
    addTearDown(room.close);
    final first = room.queue.addSong(_native);
    final second = room.queue.addSong(_native);
    room.playback.next();
    room.playback.markPlaybackStarted(first.id);
    room.playback.next();
    expect(room.playback.state.currentItem!.id, second.id);
    room.playback.markPlaybackStarted(second.id);
    room.playback.next();
    await Future<void>.delayed(Duration.zero);
    expect(room.history.entries.map((entry) => entry.queueItemId),
        [second.id, first.id]);
  });

  test('caps metadata and prunes only unreferenced part mappings', () async {
    final room = _Room(maxEntries: 3);
    addTearDown(room.close);
    await room.leave(_external(1));
    await room.leave(_external(1));
    await room.leave(_external(2));
    expect(room.history.externalPartCount, 2);
    room.history.remove(room.history.entries.last.id);
    expect(room.history.externalPartCount, 2);
    room.history.remove(room.history.entries.last.id);
    expect(room.history.externalPartCount, 1);
    for (var i = 0; i < 20; i++) {
      await room.leave(_native);
    }
    expect(room.history.entries, hasLength(3));
    expect(room.history.externalPartCount, 0);
    expect(() => room.history.entries.clear(), throwsUnsupportedError);
  });

  test('binary round trip contains no signed media URL or credentials',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.leave(_external(2));
    await room.leave(_native);
    await Future.wait([room.history.flush(), room.history.flush()]);
    final bytes = await File(room.history.filePath).readAsBytes();
    final text = utf8.decode(bytes, allowMalformed: true);
    for (final forbidden in [
      'https://',
      'token=',
      'expired-secret',
      'Cookie',
      'private-cookie'
    ]) {
      expect(text, isNot(contains(forbidden)));
    }
    expect(bytes.length, lessThan(4096));
    final ids = room.history.entries.map((e) => e.queueItemId).toList();
    room.history.dispose();
    room.history = room.newHistory();
    await room.history.ready;
    expect(room.history.entries.map((e) => e.queueItemId), ids);
    expect(room.history.externalPartCount, 1);
    expect(
        (room.history.songForEntry(room.history.entries.last)
            as DeferredPlaybackSong),
        isNotNull);
    expect(room.resolvedParts, isEmpty);
  });

  for (final kind in [
    'empty',
    'corrupt',
    'version',
    'session',
    'oversized',
    'escape'
  ]) {
    test('ignores $kind history snapshot', () async {
      final room = _Room();
      addTearDown(room.close);
      await room.leave(_external(2));
      await room.history.flush();
      final file = File(room.history.filePath);
      room.history.dispose();
      if (kind == 'empty') {
        await file.writeAsBytes([]);
      } else if (kind == 'corrupt') {
        await file.writeAsBytes([0xff, 0x23]);
      } else if (kind == 'oversized') {
        await file.writeAsBytes(List.filled(4 * 1024 * 1024 + 1, 0));
      } else {
        const codec = StandardMessageCodec();
        final data =
            codec.decodeMessage(ByteData.sublistView(await file.readAsBytes()))
                as Map;
        if (kind == 'version') data['version'] = 100;
        if (kind == 'session') data['session'] = 'another-launch';
        if (kind == 'escape') {
          ((data['parts'] as Map).values.first['assets'] as List)
              .first['path'] = '../outside.mp4';
        }
        final encoded = codec.encodeMessage(data)!;
        await file.writeAsBytes(encoded.buffer.asUint8List());
      }
      room.history = room.newHistory();
      await room.history.ready;
      expect(room.history.entries, isEmpty);
    });
  }

  test('deleting history is isolated from queue, cache and native lookup',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.leave(_native);
    final entry = room.history.entries.single;
    expect(identical(room.history.songForEntry(entry), _native), isTrue);
    final queued = room.queue.addSong(room.history.songForEntry(entry));
    final marker = File('${room.directory.path}/keep.mp4')
      ..writeAsBytesSync([1]);
    room.history.remove(entry.id);
    expect(room.queue.items.single.id, queued.id);
    expect(marker.existsSync(), isTrue);
    room.catalog.clear();
    expect(() => room.history.songForEntry(entry), throwsStateError);
  });

  test('disposal and session deletion cannot recreate the cache directory',
      () async {
    final room = _Room();
    await room.leave(_native);
    final pending = room.history.flush();
    room.history.dispose();
    await pending;
    room.directory.deleteSync(recursive: true);
    await room.history.flush();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(room.directory.existsSync(), isFalse);
    room.playback.disposeService();
    room.queue.dispose();
    room.cache.dispose();
  });

  test(
      'polling/reading never saves and many mutations coalesce to a small snapshot',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.history.ready;
    for (var i = 0; i < 500; i++) {
      room.history.entries.length;
      room.playback.syncEnginePosition(Duration(milliseconds: i));
    }
    expect(File(room.history.filePath).existsSync(), isFalse);
    for (var i = 0; i < 230; i++) {
      await room.leave(_native);
    }
    await room.history.flush();
    expect(room.history.entries, hasLength(200));
    final file = File(room.history.filePath);
    final modified = file.statSync().modified;
    expect(file.lengthSync(), lessThan(100 * 1024));
    for (var i = 0; i < 500; i++) {
      room.playback.syncEnginePosition(Duration(milliseconds: i));
      room.playback.refreshUpNext();
    }
    await room.history.flush();
    expect(file.statSync().modified, modified);
  });

  test(
      'cached DASH replay reuses both files and serves the existing HTTP bridge',
      () async {
    final room = _Room();
    addTearDown(room.close);
    final original = _external(2);
    await room.cache.ensureSongAssets(original);
    await room.leave(original);
    final replay = room.history.songForEntry(room.history.entries.single);
    expect(replay.assets.every((a) => a.uri.isScheme('file')), isTrue);
    final downloads = room.requests.length;
    await room.cache.ensurePlaybackAssets(replay);
    expect(room.resolvedParts, isEmpty);
    expect(room.requests, hasLength(downloads));
    final url = room.cache.playbackPathFor(replay.assets.first)!;
    expect(url, startsWith('http://127.0.0.1:'));
    final response =
        await http.get(Uri.parse(url), headers: {'Range': 'bytes=1-2'});
    expect(response.statusCode, 206);
    expect(response.bodyBytes, [2, 3]);
    expect(replay.videoMasterClock, isTrue);
  });

  for (final missing in ['video', 'audio', 'partial', 'after-admission']) {
    test(
        '$missing cache refreshes the selected P lazily with a new representation',
        () async {
      final room = _Room();
      addTearDown(room.close);
      final original = _external(2);
      await room.cache.ensureSongAssets(original);
      await room.leave(original);
      final replay = room.history.songForEntry(room.history.entries.single);
      final target = original.assets[missing == 'audio' ? 1 : 0];
      final path = room.cache.cachePathForAsset(target);
      if (missing == 'after-admission') {
        await room.cache.ensurePlaybackAssets(replay);
      }
      File(path).deleteSync();
      if (missing == 'partial') File('$path.part').writeAsBytesSync([9]);
      expect(room.resolvedParts, isEmpty);
      room.resolve = (source) async =>
          _external(source.page, token: 'new-url', dash: false);
      final identity = PlaybackDownloadScheduler.identityOf(replay);
      await room.cache.cacheQueuedSong(replay);
      expect(room.resolvedParts.single.page, 2);
      expect(room.resolvedParts.single.cid, 702);
      expect(replay.videoMasterClock, isFalse,
          reason: 'fresh clock/track metadata is used');
      expect(replay.assets, hasLength(1));
      expect(replay.assets.single.uri.query, contains('new-url'));
      expect(room.cache.cachePathForAsset(replay.assets.single), isNot(path));
      expect(
          File(room.cache.cachePathForAsset(replay.assets.single))
              .readAsBytesSync(),
          [1, 2, 3, 4]);
      expect(PlaybackDownloadScheduler.identityOf(replay), identity);
      expect(room.history.entries, hasLength(1));
    });
  }

  test(
      'same selected P shares concurrent preparation; P1 and P2 remain independent',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.leave(_external(1));
    await room.leave(_external(2));
    await room.leave(_external(1));
    final entries = room.history.entries;
    final first = room.history.songForEntry(entries.first);
    expect(identical(first, room.history.songForEntry(entries.last)), isTrue);
    final second = room.history.songForEntry(entries[1]);
    expect(identical(first, second), isFalse);
    final gate = Completer<void>();
    room.resolve = (source) async {
      await gate.future;
      return _external(source.page, token: 'fresh');
    };
    final tasks = [
      room.cache.cacheQueuedSong(first),
      room.cache.ensurePlaybackAssets(first)
    ];
    expect(room.resolvedParts, hasLength(1));
    gate.complete();
    await Future.wait(tasks);
    expect(room.requests, hasLength(2),
        reason: 'one video plus one audio, not two writers each');
    await room.cache.cacheQueuedSong(second);
    expect(room.resolvedParts.map((s) => s.page), [1, 2]);
    expect(room.requests, hasLength(4));
  });

  test('retry after expired source obtains a new URL and download identity',
      () async {
    final room = _Room();
    addTearDown(room.close);
    await room.leave(_external(1));
    final replay = room.history.songForEntry(room.history.entries.single);
    final identity = PlaybackDownloadScheduler.identityOf(replay);
    room.resolve = (_) async => throw StateError('source unavailable');
    await expectLater(room.cache.cacheQueuedSong(replay), throwsStateError);
    expect(PlaybackDownloadScheduler.identityOf(replay), isNot(identity));
    room.resolve =
        (source) async => _external(source.page, token: 'retry-fresh');
    await room.cache.cacheQueuedSong(replay);
    expect(room.resolvedParts, hasLength(2));
    expect(room.requests.every((url) => url.query.contains('retry-fresh')),
        isTrue);
    expect(room.history.entries, hasLength(1));
  });

  test('history preloading still supplies the existing ready standby slot',
      () async {
    final room = _Room();
    addTearDown(room.close);
    final original = _external(2);
    await room.cache.ensureSongAssets(original);
    await room.leave(original);
    final replay = room.history.songForEntry(room.history.entries.single);
    final slots =
        PlaybackSlotManager(queueService: room.queue, assetCache: room.cache);
    addTearDown(slots.dispose);
    room.queue.addSong(replay);
    for (var i = 0; i < 100 && slots.preparedSongId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(slots.preparedSongId, replay.id);
    final prepared = slots.standbySlot;
    final consumed = slots.consumeStandby(replay.id);
    expect(identical(consumed, prepared), isTrue);
    expect(consumed!.videoPath, startsWith('http://127.0.0.1:'));
    expect(consumed.vocalPath, isNotNull);
    expect(room.resolvedParts, isEmpty);
  });

  for (final progressiveName in [false, true]) {
    test(
        'worker HTTP bridge serves completed history ${progressiveName ? '.part' : 'file'}',
        () async {
      final directory = Directory.systemTemp.createTempSync('history_worker_');
      final queue = QueueService();
      final playback = PlaybackService(queueService: queue);
      final cache = PlaybackAssetCache(
          baseUrl: 'https://never.invalid',
          cacheDir: directory,
          enableNativeMediaIo: false);
      final original = _external(2);
      for (final asset in original.assets) {
        File(cache.cachePathForAsset(asset)).writeAsBytesSync([10, 11, 12, 13]);
      }
      // Hydrate known completeness without any origin download.
      await cache.ensureSongAssets(original);
      if (progressiveName) {
        for (final asset in original.assets) {
          final path = cache.cachePathForAsset(asset);
          File(path).renameSync('$path.part');
        }
      }
      final history = PlayedHistoryService(
        playbackService: playback,
        assetCache: cache,
        findCatalogSong: (_) => null,
        resolveExternalPart: (_) async =>
            throw StateError('must use complete files'),
      );
      addTearDown(() async {
        history.dispose();
        playback.disposeService();
        queue.dispose();
        cache.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      playback.setCurrentSong(original);
      playback.markPlaybackStarted(playback.state.currentItem!.id);
      playback.next();
      await Future<void>.delayed(Duration.zero);
      final replay = history.songForEntry(history.entries.single);
      await cache.ensurePlaybackAssets(replay);
      final response = await http.get(
          Uri.parse(cache.playbackPathFor(replay.assets.first)!),
          headers: {'Range': 'bytes=1-2'});
      expect(response.statusCode, 206);
      expect(response.bodyBytes, [11, 12]);
      expect(cache.ioDiagnostics.receivedBytes, 0);
    });
  }
}
