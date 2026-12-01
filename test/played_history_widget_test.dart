import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kirakara_app/data/local_db/local_database.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/engine/kirakara_stage_renderer.dart';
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
import 'package:kirakara_app/ui/theme/kirakara_theme.dart';

class _ProgressCache extends PlaybackAssetCache {
  _ProgressCache(Directory directory)
      : super(
            baseUrl: 'https://test.invalid',
            cacheDir: directory,
            httpClient: MockClient((_) async => http.Response('', 404)));
  void progressTick() => notifyListeners();
}

// This dialog test owns no native host or network server.
class _OfflineLanServer extends LanServer {
  _OfflineLanServer(
      {required super.queueService,
      required super.searchService,
      required super.playbackService,
      required super.bilibiliAccountService});
  @override
  Future<void> start({int port = 7391}) async {}
}

class _DisposeRoom extends StatefulWidget {
  const _DisposeRoom({required this.child, required this.onDispose});
  final Widget child;
  final VoidCallback onDispose;
  @override
  State<_DisposeRoom> createState() => _DisposeRoomState();
}

class _DisposeRoomState extends State<_DisposeRoom> {
  @override
  Widget build(BuildContext context) => widget.child;
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }
}

Song _song(String title) =>
    Song(id: title, title: title, category: '测试', assets: const []);

Future<ControllerScreen> _mountRoom(WidgetTester tester,
    {int historyCount = 0, int queuedCount = 0, bool playing = true}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final directory = Directory.systemTemp.createTempSync('history_ui_');
  final database = LocalDatabase(dbPath: ':memory:')..open();
  final search = SearchService(db: database);
  final queue = QueueService();
  final playback = PlaybackService(queueService: queue);
  final cache = _ProgressCache(directory);
  final slots = PlaybackSlotManager(queueService: queue);
  final settings = SettingsService(
      settingsFilePath: '${directory.path}/settings.json',
      initialCacheDirectoryPath: directory.path)
    ..setCustomAnnouncement('');
  final account =
      BilibiliAccountService(sessionFilePath: '${directory.path}/account.json');
  final display = DisplayManager();
  final show = KirakaraShowService(playbackService: playback);
  final cast = CastService();
  final history = PlayedHistoryService(
    playbackService: playback,
    assetCache: cache,
    findCatalogSong: (id) => _song(id),
    resolveExternalPart: (_) async => throw StateError('not used'),
    saveDelay: const Duration(hours: 1),
  );
  final lan = _OfflineLanServer(
      queueService: queue,
      searchService: search,
      playbackService: playback,
      bilibiliAccountService: account);
  final screen = ControllerScreen(
    searchService: search,
    queueService: queue,
    playbackService: playback,
    playedHistoryService: history,
    assetCache: cache,
    slotManager: slots,
    settingsService: settings,
    bilibiliAccountService: account,
    displayManager: display,
    kirakaraShowService: show,
    castService: cast,
    lanServer: lan,
    stageRenderer: KirakaraStageRenderer(showService: show),
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('kirakara/window'), (_) async => false);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await show.dispose();
    database.close();
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('kirakara/window'), null);
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {/* async cleanup */}
  });
  await tester.pumpWidget(_DisposeRoom(
    onDispose: () {
      history.dispose();
      playback.disposeService();
      slots.dispose();
      cache.dispose();
      queue.dispose();
      settings.dispose();
      account.dispose();
      display.dispose();
      cast.dispose();
      lan.qrImages.dispose();
    },
    child: TickerMode(
        enabled: false,
        child: MaterialApp(theme: buildKirakaraTheme(), home: screen)),
  ));
  await tester.pump();
  for (var i = 0; i < historyCount; i++) {
    playback.setCurrentSong(_song('已唱曲目$i'));
    playback.markPlaybackStarted(playback.state.currentItem!.id);
    playback.next();
    await tester.pump();
  }
  if (playing) playback.setCurrentSong(_song('当前歌曲'));
  for (var i = 0; i < queuedCount; i++) {
    queue.addSong(_song('待播曲目$i'));
  }
  await tester.pump();
  await tester.tap(find.text('点歌列表'));
  await tester.pumpAndSettle();
  return screen;
}

void main() {
  testWidgets('only queue tabs keep surfaces unchanged on hover and press',
      (tester) async {
    await _mountRoom(tester, historyCount: 1, queuedCount: 1);
    final inactiveTab = find.widgetWithText(TextButton, '已唱 1');
    final tab = tester.widget<TextButton>(inactiveTab);
    final idle = tab.style!.foregroundColor!.resolve({})!;
    expect(idle.a, lessThan(0.5));
    expect(tab.child, isA<SizedBox>());
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(inactiveTab));
    await tester.pump();
    final hoverText = tester.widget<RichText>(find
        .descendant(of: inactiveTab, matching: find.byType(RichText))
        .first);
    expect(hoverText.text.style!.color!.a, greaterThan(idle.a));
    await mouse.down(tester.getCenter(inactiveTab));
    await tester.pump();
    final pressedText = tester.widget<RichText>(find
        .descendant(of: inactiveTab, matching: find.byType(RichText))
        .first);
    expect(pressedText.text.style!.color, hoverText.text.style!.color);
    await mouse.up();
    await tester.pumpAndSettle();
    final tabs = [
      tester.widget<TextButton>(find.widgetWithText(TextButton, '待播 1')),
      tester.widget<TextButton>(find.widgetWithText(TextButton, '已唱 1')),
    ];
    for (final style in tabs.map((button) => button.style!)) {
      final background = style.backgroundColor?.resolve({});
      final side = style.side?.resolve({});
      for (final state in [
        WidgetState.hovered,
        WidgetState.pressed,
        WidgetState.focused
      ]) {
        expect(style.overlayColor!.resolve({state}), Colors.transparent);
        expect(style.backgroundColor?.resolve({state}), background);
        expect(style.side?.resolve({state}), side);
      }
      expect(style.splashFactory, NoSplash.splashFactory);
      expect(style.animationDuration, Duration.zero);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('all non-tab queue buttons keep normal hover and ripple',
      (tester) async {
    final screen = await _mountRoom(tester, historyCount: 1, queuedCount: 1);
    void expectNormalFeedback(Finder button) {
      final ink = tester.widget<InkResponse>(find.descendant(
          of: button,
          matching: find.byWidgetPredicate((widget) => widget is InkResponse)));
      final theme = Theme.of(tester.element(button));
      expect(ink.splashFactory ?? theme.splashFactory,
          isNot(NoSplash.splashFactory));
      for (final state in [WidgetState.hovered, WidgetState.pressed]) {
        final overlay = ink.overlayColor?.resolve({state}) ??
            (state == WidgetState.hovered
                ? ink.hoverColor
                : ink.highlightColor) ??
            (state == WidgetState.hovered
                ? theme.hoverColor
                : theme.highlightColor);
        expect(overlay.a, greaterThan(0));
      }
    }

    expectNormalFeedback(find.byTooltip('顶到下一首'));
    expectNormalFeedback(find.byTooltip('移除'));
    await tester.tap(find.text('已唱 1'));
    await tester.pumpAndSettle();
    expectNormalFeedback(find.widgetWithText(TextButton, '点歌'));
    expectNormalFeedback(find.byTooltip('顶到下一首'));
    expectNormalFeedback(find.byTooltip('移除'));
    await tester.tap(find.text('待播 1'));
    await tester.pumpAndSettle();
    screen.queueService.markFailed(screen.queueService.items.single.id, 'test');
    await tester.pump();
    expectNormalFeedback(find.byTooltip('重试下载'));
    final close = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == '关闭');
    expect(tester.widget<IconButton>(close).style, isNull);
    expectNormalFeedback(close);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets(
      'divider tabs share fixed playing row, size and isolated history actions',
      (tester) async {
    final screen = await _mountRoom(tester, historyCount: 2, queuedCount: 2);
    final dialog = find.byType(Dialog);
    final before = tester.getSize(dialog);
    expect(find.byKey(const ValueKey('queue-current')), findsOneWidget);
    expect(find.text('待播 2'), findsOneWidget);
    expect(find.text('已唱 2'), findsOneWidget);
    await tester.tap(find.text('已唱 2'));
    await tester.pumpAndSettle();
    expect(tester.getSize(dialog), before);
    expect(find.byKey(const ValueKey('queue-current')), findsOneWidget);
    expect(find.text('已唱曲目1'), findsOneWidget);
    final entry = screen.playedHistoryService.entries.first;
    final row = find.byKey(ValueKey('history-${entry.id}'));
    await tester.tap(find.descendant(of: row, matching: find.text('点歌')));
    await tester.pump();
    expect(screen.queueService.items.last.song.id, entry.songId);
    expect(screen.playedHistoryService.entries, hasLength(2));
    await tester
        .tap(find.descendant(of: row, matching: find.byTooltip('顶到下一首')));
    await tester.pump();
    expect(screen.queueService.items.first.song.id, entry.songId);
    expect(screen.queueService.items.first.id,
        isNot(screen.queueService.items.last.id));
    final queued = screen.queueService.items.length;
    await tester.tap(find.descendant(of: row, matching: find.byTooltip('移除')));
    await tester.pump();
    expect(screen.playedHistoryService.entries, hasLength(1));
    expect(screen.queueService.items, hasLength(queued));
    expect(find.text('已唱 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('idle can open history and re-request starts normal playback',
      (tester) async {
    final screen = await _mountRoom(tester, historyCount: 1, playing: false);
    expect(find.byKey(const ValueKey('queue-current')), findsNothing);
    await tester.tap(find.text('已唱 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('点歌'));
    await tester.pumpAndSettle();
    expect(screen.playbackService.state.currentSong!.id, '已唱曲目0');
    expect(screen.playedHistoryService.entries, hasLength(1));
    expect(find.byKey(const ValueKey('queue-current')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty history stays inside fixed popup', (tester) async {
    await _mountRoom(tester, playing: false);
    final before = tester.getSize(find.byType(Dialog));
    await tester.tap(find.text('已唱 0'));
    await tester.pumpAndSettle();
    expect(find.text('还没有已唱歌曲'), findsOneWidget);
    expect(tester.getSize(find.byType(Dialog)), before);
    await tester.tap(find.text('待播 0'));
    await tester.pumpAndSettle();
    expect(find.text('队列为空，去点一首歌吧'), findsOneWidget);
  });

  testWidgets(
      'history preserves scroll and ignores cache progress notifications',
      (tester) async {
    final screen = await _mountRoom(tester, historyCount: 20, queuedCount: 20);
    final pending = find.byKey(const PageStorageKey('pending-queue'));
    await tester.drag(pending, const Offset(0, -200));
    await tester.pumpAndSettle();
    final pendingOffset = tester
        .state<ScrollableState>(
            find.descendant(of: pending, matching: find.byType(Scrollable)))
        .position
        .pixels;
    await tester.tap(find.text('已唱 20'));
    await tester.pumpAndSettle();
    final historyList = find.byKey(const PageStorageKey('played-history'));
    await tester.drag(historyList, const Offset(0, -240));
    await tester.pumpAndSettle();
    final historyOffset = tester
        .state<ScrollableState>(
            find.descendant(of: historyList, matching: find.byType(Scrollable)))
        .position
        .pixels;
    final visibleRow = find
        .byWidgetPredicate((widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith('history-') &&
            widget.runtimeType.toString() == '_QueueItemRow')
        .first;
    final before = tester.widget(visibleRow);
    (screen.assetCache as _ProgressCache).progressTick();
    await tester.pump();
    expect(identical(tester.widget(visibleRow), before), isTrue);
    await tester.tap(find.text('待播 20'));
    await tester.pumpAndSettle();
    expect(
        tester
            .state<ScrollableState>(
                find.descendant(of: pending, matching: find.byType(Scrollable)))
            .position
            .pixels,
        closeTo(pendingOffset, 0.1));
    await tester.tap(find.text('已唱 20'));
    await tester.pumpAndSettle();
    expect(
        tester
            .state<ScrollableState>(find.descendant(
                of: historyList, matching: find.byType(Scrollable)))
            .position
            .pixels,
        closeTo(historyOffset, 0.1));
    expect(find.byKey(const ValueKey('queue-current')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
