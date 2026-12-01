import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/services/bilibili_resolver.dart';

class _LocalApiClient implements HttpClient {
  _LocalApiClient(this.client, this.port);
  final HttpClient client;
  final int port;
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  Future<HttpClientRequest> getUrl(Uri url) => client.getUrl(url.replace(
      scheme: 'http', host: InternetAddress.loopbackIPv4.address, port: port));
  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LocalApi extends HttpOverrides {
  _LocalApi(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _LocalApiClient(super.createHttpClient(context), port);
}

void main() {
  test(
      'URL and selected-page entry points both preserve independent P identities',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <Uri>[];
    final subscription = server.listen((request) async {
      requests.add(request.uri);
      request.response.headers.contentType = ContentType.json;
      final isView = request.uri.path.endsWith('/view');
      request.response.write(jsonEncode({
        'code': 0,
        'data': isView
            ? {
                'bvid': 'BV1test12345',
                'title': '多 P 歌曲',
                'duration': 240,
                'owner': {'name': 'UP主', 'mid': 123},
                'pages': [
                  {'cid': 701, 'part': '第一首', 'duration': 90},
                  {'cid': 702, 'part': '第二首', 'duration': 150},
                ],
              }
            : {
                'quality': 80,
                'dash': {
                  'video': [
                    {
                      'id': 80,
                      'codecid': 7,
                      'baseUrl': 'https://media.invalid/video.m4s'
                    }
                  ],
                  'audio': [
                    {'id': 30280, 'baseUrl': 'https://media.invalid/audio.m4s'}
                  ],
                },
              },
      }));
      await request.response.close();
    });
    addTearDown(() async {
      await subscription.cancel();
      await server.close(force: true);
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      final selectedUrl = await resolveBilibiliUrl(
          'https://www.bilibili.com/video/BV1test12345/?p=2');
      final source = selectedUrl.song.externalSource!;
      expect(source.page, 2);
      expect(source.cid, 702);
      expect(source.partTitle, '第二首');
      expect(source.durationSeconds, 150);
      final selectedPage = await resolveBilibiliPage(
        bvid: selectedUrl.bvid,
        pageInfo: selectedUrl.pages.first,
        ownerName: selectedUrl.ownerName,
        ownerMid: selectedUrl.ownerMid,
        mainTitle: selectedUrl.song.title,
      );
      final first = selectedPage.song.externalSource!;
      expect(first.page, 1);
      expect(first.cid, 701);
      expect(first.key, isNot(source.key));
      expect(first.ownerName, 'UP主');
      expect(
          requests
              .where((url) => url.path.endsWith('/playurl'))
              .map((url) => url.queryParameters['cid']),
          ['702', '701']);
    }, _LocalApi(server.port));
  });
}
