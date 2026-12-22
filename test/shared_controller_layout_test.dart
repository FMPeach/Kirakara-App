import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/data/local_db/local_database.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/playback_state.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/engine/stage_renderer.dart';
import 'package:kirakara_app/services/android_playback_policy.dart';
import 'package:kirakara_app/services/bilibili_account_service.dart';
import 'package:kirakara_app/services/cast_service.dart';
import 'package:kirakara_app/services/display_manager.dart';
import 'package:kirakara_app/services/kirakara_show_service.dart';
import 'package:kirakara_app/services/lan_server.dart';
import 'package:kirakara_app/services/played_history_service.dart';
import 'package:kirakara_app/services/playback_asset_cache.dart';
import 'package:kirakara_app/services/playback_service.dart';
import 'package:kirakara_app/services/playback_slot_manager.dart';
import 'package:kirakara_app/services/queue_service.dart';
import 'package:kirakara_app/services/search_service.dart';
import 'package:kirakara_app/services/settings_service.dart';
import 'package:kirakara_app/ui/screens/controller_screen.dart';
import 'package:kirakara_app/ui/shell/controller_shell.dart';
import 'package:kirakara_app/ui/widgets/kira_design_canvas.dart';
import 'package:kirakara_app/ui/shell/cast_picture.dart';
import 'package:kirakara_app/ui/shell/controller_services.dart';
import 'package:kirakara_app/ui/theme/kirakara_theme.dart';

class _Offline extends LanServer {
  _Offline(
      {required super.queueService,
      required super.playbackService,
      required super.searchService,
      required super.bilibiliAccountService});
  @override
  Future<void> start({int port = 7391}) async {}
}

class _Cast extends CastService {
  CastState _state = CastState.idle;
  VoidCallback? onStop;

  @override
  bool get isCasting => _state == CastState.casting;

  @override
  bool get isEnabled => _state != CastState.idle;

  @override
  CastState get state => _state;

  void change(CastState next) {
    _state = next;
    notifyListeners();
  }

  @override
  Future<void> disableCastMode({KirakaraShowService? showService}) async {
    onStop?.call();
    change(CastState.idle);
  }
}

class _Stage implements StageRenderer {
  @override
  Widget buildStage(
          {required PlaybackState playbackState,
          required MediaFrame mediaFrame,
          required RenderPreset preset}) =>
      const ColoredBox(key: ValueKey('android-texture'), color: Colors.black);
}

class _NoLan implements LanServer {
  @override
  Uri? get localUri => null;
  @override
  Future<void> refreshAddress() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('Android picture controls follow the active Cast window',
      (tester) async {
    const channel = MethodChannel('kirakara/android_session');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method}:${call.arguments}');
      return null;
    });
    Future<void> send(String method, [Object? value]) async {
      await messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, value)), (_) {});
      await tester.pump();
    }

    final queue = QueueService();
    final playback = PlaybackService(queueService: queue);
    final cast = _Cast();
    final show = KirakaraShowService(playbackService: playback);
    final assets = ValueNotifier(0);
    final policy = AndroidPlaybackPolicy(playback, show, _NoLan(), cast);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      policy.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      assets.dispose();
      await show.dispose();
      cast.dispose();
      playback.dispose();
      queue.dispose();
    });
    final cover = MediaAsset(
        id: 'cover', type: MediaAssetType.cover, uri: Uri.parse('/art.png'));
    final song = Song(id: '1', title: '第一首', category: 'test', assets: [cover]);
    playback.setCurrentSong(song);
    cast.change(CastState.searching);
    await tester.pump();
    expect(calls, ['castSession:true']);
    cast.change(CastState.casting);
    await send('pictureControl', 'pause');
    expect(playback.state.isPlaying, isTrue);
    await tester.pumpWidget(MaterialApp(
        home: KiraDesignCanvas(
            child: CastPicture(
                visible: policy.pictureInPicture,
                playback: playback,
                show: show,
                assets: assets,
                child: const Text('点歌界面')))));
    final controller = tester.element(find.text('点歌界面'));
    await send('pictureInPicture', true);
    expect(find.text('点歌界面'), findsNothing);
    expect(find.text('第一首'), findsOneWidget);
    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    final file = File('assets/branding/app_icon.png');
    await tester.runAsync(() => precacheImage(FileImage(file), controller));
    cover.cachedPath = file.path;
    assets.value++;
    await tester.pump();
    final artwork = tester.widget<Image>(find.byType(Image));
    expect(artwork.image, FileImage(file));
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    assets.value++;
    await tester.pump();
    expect(tester.widget<Image>(find.byType(Image)), same(artwork));
    playback.syncEnginePosition(const Duration(seconds: 18));
    playback.changeVolumeBy(6);
    await tester.pump();
    expect(calls, ['castSession:true', 'castWindow:playing']);
    await send('pictureControl', 'pause');
    expect(calls.last, 'castWindow:paused');
    expect(find.text('已暂停'), findsOneWidget);
    await send('pictureControl', 'play');
    expect(calls.last, 'castWindow:playing');
    await send('pictureControl', 'replay');
    expect(playback.replayRevision, 1);
    const noCover = Song(id: '2', title: '第二首', category: 'test', assets: []);
    queue.addSong(noCover);
    await send('pictureControl', 'next');
    expect(find.text('第二首'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await send('pictureControl', 'next');
    expect(calls.last, 'castWindow:idle');
    expect(find.text('等待点歌'), findsOneWidget);
    await send('pictureClosed');
    expect(cast.state, CastState.idle);
    cast.change(CastState.casting);
    playback.setCurrentSong(song);
    await send('pictureInPicture', false);
    expect(tester.element(find.text('点歌界面')), same(controller));
    expect(cast.isCasting, isTrue);
    expect(playback.state.isPlaying, isTrue);
    await send('pictureInPicture', true);
    policy.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(cast.isCasting, isTrue);
    expect(playback.state.isPlaying, isTrue);
    final waiting = queue.addSong(noCover);
    final current = playback.state.currentItem;
    var stops = 0;
    cast.onStop = () {
      expect(playback.state.isPlaying, isFalse);
      stops++;
    };
    await send('pictureInPicture', false);
    expect(cast.isCasting, isTrue);
    await send('pictureClosed');
    await send('pictureClosed');
    expect(stops, 1);
    expect(cast.state, CastState.idle);
    await send('pictureControl', 'play');
    expect(playback.state.isPlaying, isFalse);
    expect(calls.last, 'castSession:false');
    await send('pictureInPicture', false);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pump();
    expect(playback.state.isPlaying, isFalse);
    expect(playback.state.currentItem, same(current));
    expect(queue.nextPlayableItem, same(waiting));
    expect(tester.element(find.text('点歌界面')), same(controller));
  });

  testWidgets(
      'Android uses the PC controller, dialogs and a single landscape viewport',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('android-layout');
    final db = LocalDatabase(dbPath: ':memory:')..open();
    final search = SearchService(db: db);
    final q = QueueService();
    final p = PlaybackService(queueService: q);
    final cache =
        PlaybackAssetCache(baseUrl: 'https://test.invalid', cacheDir: dir);
    final slots = PlaybackSlotManager(queueService: q);
    final b =
        BilibiliAccountService(sessionFilePath: '${dir.path}/account.json');
    final lan = _Offline(
        queueService: q,
        playbackService: p,
        searchService: search,
        bilibiliAccountService: b);
    final show = KirakaraShowService(playbackService: p);
    final cast = _Cast();
    final history = PlayedHistoryService(
        playbackService: p,
        assetCache: cache,
        findCatalogSong: (_) => null,
        resolveExternalPart: (_) async => throw StateError('offline'));
    final settings = SettingsService(
        settingsFilePath: '${dir.path}/settings.json',
        initialCacheDirectoryPath: dir.path);
    final display = DisplayManager(supportsIndependentStage: false);
    await display.detectDisplays();
    await display.savePreference(DisplayMode.dualScreen);
    await display.openStageWindow(preview: false);
    await display.openStageWindow();
    expect(display.mode, DisplayMode.singleScreen);
    expect(display.stageDisplays, isEmpty);
    expect(display.stagePreviewVisible, isFalse);
    final services = ControllerServices(
        searchService: search,
        queueService: q,
        playbackService: p,
        playedHistoryService: history,
        assetCache: cache,
        slotManager: slots,
        settingsService: settings,
        bilibiliAccountService: b,
        displayManager: display,
        kirakaraShowService: show,
        castService: cast,
        lanServer: lan,
        stageRenderer: _Stage());
    const channel = MethodChannel('kirakara/android_session');
    final messenger = tester.binding.defaultBinaryMessenger;
    const window = MethodChannel('kirakara/window');
    messenger.setMockMethodCallHandler(window, (_) async => false);
    var request = false;
    var requests = 0;
    var releases = 0;
    Future<void> focus(String event) async {
      await messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall(event)), (_) {});
      await tester.pump();
    }

    final sessions = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'castSession') sessions.add(call.arguments as bool);
      if (call.method == 'request') requests++;
      if (call.method == 'release') releases++;
      return call.method == 'request' ? request : null;
    });
    final policy = AndroidPlaybackPolicy(p, show, lan, cast);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      policy.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(window, null);
      tester.view.resetPadding();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetViewInsets();
      await show.dispose();
      history.dispose();
      slots.dispose();
      cache.dispose();
      p.disposeService();
      q.dispose();
      lan.qrImages.dispose();
      b.dispose();
      settings.dispose();
      cast.dispose();
      display.dispose();
      await db.close();
      dir.deleteSync(recursive: true);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(886, 360);
    await tester.pumpWidget(MaterialApp(
      theme: buildKirakaraTheme(),
      builder: KiraDesignCanvas.fitNavigator,
      home: ControllerShell(services: services),
    ));
    await tester.pump();
    final stage =
        find.byKey(const ValueKey('android-texture'), skipOffstage: false);
    final anchor = tester.element(stage);
    final screen = find.byType(ControllerScreen);
    expect(screen, findsOneWidget);
    expect(find.byType(KiraDesignCanvas), findsOneWidget);
    expect(find.text('歌名点歌'), findsOneWidget);
    expect(find.text('外链点歌'), findsOneWidget);
    expect(find.text('点歌列表'), findsOneWidget);
    expect(find.byTooltip('设置'), findsOneWidget);
    for (final size in const [
      Size(886, 360),
      Size(360, 820),
      Size(1280, 800),
      Size(1024, 768),
      Size(320, 480),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      expect(tester.element(stage), same(anchor));
      expect(tester.getSize(screen), KiraDesignCanvas.stageSize);
      expect(MediaQuery.orientationOf(tester.element(screen)),
          Orientation.landscape);
      final portrait = size.height > size.width;
      final rect = MatrixUtils.transformRect(
        tester.renderObject<RenderBox>(screen).getTransformTo(null),
        Offset.zero & KiraDesignCanvas.stageSize,
      );
      expect(rect.center.dx, closeTo(size.width / 2, 0.001));
      expect(rect.center.dy, closeTo(size.height / 2, 0.001));
      expect(
          rect.width / rect.height, closeTo(portrait ? 9 / 16 : 16 / 9, 0.001));
      expect(rect.width, lessThanOrEqualTo(size.width + 0.001));
      expect(rect.height, lessThanOrEqualTo(size.height + 0.001));
      expect(tester.takeException(), isNull);
    }
    tester.view.devicePixelRatio = 2.75;
    tester.view.physicalSize = const Size(2460, 1080);
    tester.view.padding = const FakeViewPadding(left: 80);
    await tester.pump();
    await tester.tap(find.text('点歌列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('待播 0'), findsOneWidget);
    final dialog = find.byType(Dialog);
    expect(
        MediaQuery.sizeOf(tester.element(dialog)), KiraDesignCanvas.stageSize);
    expect(tester.getCenter(dialog).dx, closeTo(1270 / 2.75, 0.01));
    await tester.tap(find.text('已唱 0'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(Dialog), findsNothing);
    await tester.tap(find.text('投屏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('无线投屏'), findsOneWidget);
    expect(find.text('双屏异显'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.element(stage), same(anchor));
    await tester.tap(find.text('歌名点歌'));
    await tester.pump();
    expect(stage, findsNothing);
    await tester.enterText(find.byType(TextField), '日本語');
    tester.view.viewInsets = const FakeViewPadding(bottom: 480);
    await tester.pump();
    expect(find.text('日本語'), findsOneWidget);
    expect(tester.getBottomRight(screen).dy, closeTo(600 / 2.75, 0.01));
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(stage, findsOneWidget);
    final exitPrompt = find.text('确定要退出Kirakara吗？');
    expect(exitPrompt, findsNothing);
    var exits = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    Future<void> back() async {
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await back();
    expect(find.text('退出'), findsOneWidget);
    expect(exitPrompt, findsOneWidget);
    await back();
    expect(exitPrompt, findsNothing);
    expect(exits, 0);
    expect(sessions, isEmpty);
    cast.change(CastState.searching);
    cast.change(CastState.casting);
    await tester.pump();
    expect(find.text('Stage 正在投屏输出'), findsOneWidget);
    expect(stage, findsNothing);
    await back();
    expect(exitPrompt, findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(exits, 0);
    expect(cast.isCasting, isTrue);
    await back();
    await tester.tap(find.text('确定'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(exits, 1);
    cast.change(CastState.idle);
    await tester.pump();
    expect(sessions, [true, false]);
    sessions.clear();
    expect(stage, findsOneWidget);
    const song =
        Song(id: 'repeat', title: '同一首', category: 'fixture', assets: []);
    p.setCurrentSong(song);
    var granted = false;
    expect(show.authorizePlayback!(() => granted = true), isFalse);
    await tester.pump();
    expect(granted, isFalse);
    expect(p.state.isPlaying, isFalse);
    request = true;
    p.play();
    show.authorizePlayback!(() => granted = true);
    await tester.pump();
    expect(granted, isTrue);
    final original = p.state.currentItem;
    policy.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(p.state.isPlaying, isFalse);
    expect(p.state.currentItem, same(original));
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.state.isPlaying, isTrue);
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    p.setCurrentSong(song, startPlaying: false);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.state.isPlaying, isFalse);
    expect(sessions, isEmpty);

    // Home during negotiation must not cancel the receiver. Once connected,
    // LAN commands and the next song no longer require local audio focus.
    p.play();
    cast.change(CastState.searching);
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    expect(p.state.isPlaying, isFalse);
    cast.change(CastState.casting);
    await tester.pump();
    expect(p.state.isPlaying, isTrue);
    expect(cast.isCasting, isTrue);
    request = false;
    final beforeCast = requests;
    expect(show.authorizePlayback!(() {}), isTrue);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    policy.didChangeAppLifecycleState(AppLifecycleState.paused);
    expect(p.state.isPlaying, isTrue);
    expect(cast.isCasting, isTrue);
    expect(show.authorizePlayback!(() {}), isTrue);
    await focus('loss');
    await focus('transient');
    expect(p.state.isPlaying, isTrue);
    p.pause();
    await focus('gain');
    expect(p.state.isPlaying, isFalse);
    p.play();
    expect(show.authorizePlayback!(() {}), isTrue);
    expect(requests, beforeCast);
    expect(sessions, [true]);
    cast.change(CastState.idle);
    await tester.pump();
    expect(p.state.isPlaying, isFalse);
    expect(sessions, [true, false]);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.state.isPlaying, isTrue);
    p.pause();
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    expect(p.state.isPlaying, isFalse);

    request = true;
    p.play();
    show.authorizePlayback!(() {});
    await tester.pump();
    final beforeRelease = releases;
    cast.change(CastState.casting);
    await tester.pump();
    expect(releases, beforeRelease + 1);
    await focus('loss');
    expect(p.state.isPlaying, isTrue);
    // Back to the local route: denial must pause the song.
    request = false;
    cast.change(CastState.idle);
    await tester.pump();
    expect(p.state.isPlaying, isFalse);
  });
}
