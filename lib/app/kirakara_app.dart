import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../config/server_endpoints.dart';
import '../data/catalog/catalog_client.dart';
import '../data/catalog/catalog_endpoint_selector.dart';
import '../data/local_db/local_database.dart';
import '../engine/kirakara_stage_renderer.dart';
import '../engine/stage_renderer.dart';
import '../services/android_playback_policy.dart';
import '../services/bilibili_account_service.dart';
import '../services/bilibili_resolver.dart';
import '../services/audience_overlay_service.dart';
import '../services/cast_service.dart';
import '../services/cast_diagnostics.dart';
import '../services/display_manager.dart';
import '../services/native_window_service.dart';
import '../services/kirakara_show_ffi.dart';
import '../services/kirakara_show_service.dart';
import '../services/lan_server.dart';
import '../services/lan_network_info.dart';
import '../services/playback_asset_cache.dart';
import '../services/playback_service.dart';
import '../services/played_history_service.dart';
import '../services/playback_slot_manager.dart';
import '../services/queue_service.dart';
import '../services/search_service.dart';
import '../services/settings_service.dart';
import '../ui/shell/cast_picture.dart';
import '../ui/shell/controller_services.dart';
import '../ui/shell/controller_shell.dart';
import '../ui/theme/kirakara_theme.dart';
import '../ui/widgets/kira_design_canvas.dart';

class KirakaraApp extends StatefulWidget {
  const KirakaraApp({
    super.key,
    required this.databasePath,
    this.cacheDirectoryPath,
    this.settingsFilePath,
    this.lanServerBindAddress,
    this.androidShow,
  });

  final String databasePath;
  final String? cacheDirectoryPath;
  final String? settingsFilePath;
  final InternetAddress? lanServerBindAddress;
  final KirakaraShowFFI? androidShow;

  @override
  State<KirakaraApp> createState() => _KirakaraAppState();
}

class _KirakaraAppState extends State<KirakaraApp> {
  late final LocalDatabase _localDb;
  late final HttpCatalogClient _catalogClient;
  late final SearchService searchService;
  late final QueueService queueService;
  late final PlaybackService playbackService;
  late final PlayedHistoryService playedHistoryService;
  late final DisplayManager displayManager;
  late final CastService castService;
  late final LanServer lanServer;
  late final AudienceOverlayService _audienceOverlay;
  late final PlaybackAssetCache _assetCache;
  late final PlaybackSlotManager _slotManager;
  late final SettingsService settingsService;
  late final BilibiliAccountService bilibiliAccountService;
  late final KirakaraShowService kirakaraShowService;
  late final StageRenderer stageRenderer;
  AndroidPlaybackPolicy? _androidSession;
  AppLifecycleListener? _displayLifecycle;

  @override
  void initState() {
    super.initState();
    _localDb = LocalDatabase(dbPath: widget.databasePath);
    _localDb.open(); // 同步打开，确保 SearchService 可用
    final catalogEndpointSelector = CatalogEndpointSelector(
      primaryBaseUrl: ServerEndpoints.songService,
      fallbackBaseUrl: ServerEndpoints.localSongService,
    );
    _catalogClient = HttpCatalogClient(
      baseUrl: ServerEndpoints.songService,
      endpointSelector: catalogEndpointSelector,
    );
    final cacheRoot = Directory(
      widget.cacheDirectoryPath ??
          p.join(Directory.systemTemp.path, 'Kirakara_Cache'),
    );
    _assetCache = PlaybackAssetCache(
      baseUrl: ServerEndpoints.songService.toString(),
      endpointSelector: catalogEndpointSelector,
      cacheRoot: cacheRoot,
    );

    // 先用 fallback 数据初始化 SearchService，等同步完成后再刷新
    searchService = SearchService(db: _localDb);
    queueService = QueueService();

    playbackService = PlaybackService(
      queueService: queueService,
    );
    playbackService.refreshUpNext();
    _slotManager = PlaybackSlotManager(
      queueService: queueService,
      assetCache: _assetCache,
      onQueueAvailabilityChanged: playbackService.refreshUpNext,
    );
    final settingsFilePath =
        widget.settingsFilePath ?? p.join(cacheRoot.path, 'settings.json');
    settingsService = SettingsService(
      initialCacheDirectoryPath: cacheRoot.path,
      settingsFilePath: settingsFilePath,
    )..addListener(_applySettings);
    unawaited(settingsService.load());
    bilibiliAccountService = BilibiliAccountService(
      sessionFilePath: p.join(
        p.dirname(settingsFilePath),
        'bilibili_session.json',
      ),
    );
    unawaited(bilibiliAccountService.load());
    playedHistoryService = PlayedHistoryService(
      playbackService: playbackService,
      assetCache: _assetCache,
      findCatalogSong: searchService.songById,
      resolveExternalPart: (source) async {
        final result = await resolveBilibiliPage(
          bvid: source.videoId,
          pageInfo: BilibiliPageInfo(
            cid: source.cid,
            title: source.partTitle,
            page: source.page,
            duration: source.durationSeconds,
          ),
          ownerName: source.ownerName,
          ownerMid: source.ownerMid,
          mainTitle: source.mainTitle,
          preferredQuality: bilibiliAccountService.preferredQualityQn,
          cookieHeader: bilibiliAccountService.cookieHeader,
        ).onError<BilibiliResolveError>((error, _) => throw StateError(error.message));
        return result.song;
      },
    );
    kirakaraShowService = KirakaraShowService(
      playbackService: playbackService,
      assetCache: _assetCache,
      slotManager: _slotManager,
      bufferingHudEnabled: () => settingsService.audienceOverlay.actionEnabled,
    )..start(engine: widget.androidShow);
    final stageHostHandle =
        Platform.isIOS ? kirakaraShowService.nativeHandleAddress : 0;
    displayManager = DisplayManager(
      nativeWindowService: NativeWindowService(stageHostHandle: stageHostHandle),
      supportsIndependentStage:
          !Platform.isAndroid && (!Platform.isIOS || stageHostHandle != 0),
    );
    castService = CastService();
    if (Platform.isWindows) castService.diagnostics = CastDiagnostics();
    if (Platform.isMacOS && widget.settingsFilePath != null) {
      castService.diagnostics = CastDiagnostics(
        directory: Directory(p.join(
          p.dirname(widget.settingsFilePath!),
          'CastDiagnostics',
        )),
      );
    }
    lanServer = LanServer(
      queueService: queueService,
      searchService: searchService,
      playbackService: playbackService,
      bilibiliAccountService: bilibiliAccountService,
      assetCache: _assetCache,
      bindAddress: widget.lanServerBindAddress,
      networkInfoResolver: LanNetworkInfo.read,
    );
    stageRenderer = KirakaraStageRenderer(showService: kirakaraShowService);
    _audienceOverlay = AudienceOverlayService(
        queue: queueService,
        playback: playbackService,
        settings: settingsService,
        lan: lanServer,
        sink: kirakaraShowService.audienceHud,
        announcementSink: kirakaraShowService.setStageOverlayState);
    if (Platform.isAndroid) {
      _androidSession = AndroidPlaybackPolicy(
          playbackService, kirakaraShowService, lanServer, castService);
    } else if (displayManager.supportsIndependentStage) {
      displayManager.onStageDisplayAttached = _onStageDisplayHotPlugged;
      displayManager.addListener(_syncDisplayOutput);
      displayManager.startHotPlugDetection();
      if (Platform.isIOS) {
        kirakaraShowService.setFramePolling(
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
        );
        _displayLifecycle = AppLifecycleListener(
          onStateChange: (state) => kirakaraShowService.setFramePolling(
            state == AppLifecycleState.resumed,
          ),
          onResume: displayManager.detectDisplays,
        );
      }
      unawaited(displayManager.detectDisplays());
    }
    unawaited(_syncCatalog());
  }

  Future<void> _syncCatalog({int attempt = 0}) async {
    try {
      final manifest = await _catalogClient.fetchManifest();
      if (!mounted) return;
      _localDb.replaceAll(manifest);
      searchService.labelMaps = manifest.labelMaps;
      searchService.invalidateCache();
      if (mounted) {
        setState(() {
          // SearchService 下次读取 featuredSongs 时自动从 DB 取
        });
      }
    } catch (e) {
      debugPrint('Catalog sync failed; keeping the local catalog index: $e');
      const delays = [Duration(seconds: 3), Duration(seconds: 10)];
      if (Platform.isIOS && mounted && e is CatalogEndpointUnavailableException &&
          attempt < delays.length && searchService.featuredSongs.isEmpty) {
        await Future<void>.delayed(delays[attempt]);
        if (mounted) await _syncCatalog(attempt: attempt + 1);
      }
    }
  }

  void _applySettings() {
    _slotManager.setPrefetchLookahead(settingsService.prefetchLookahead);
  }

  void _syncDisplayOutput() {
    if (!Platform.isIOS && displayManager.mode == DisplayMode.previewWindow) {
      return;
    }
    final stageDisplay = displayManager.mode == DisplayMode.dualScreen
        ? displayManager.stageDisplay
        : null;
    if (stageDisplay == null) {
      kirakaraShowService.setStageWindowVisible(false);
      return;
    }

    kirakaraShowService.setStageWindowRect(
      x: stageDisplay.left,
      y: stageDisplay.top,
      width: stageDisplay.width,
      height: stageDisplay.height,
    );
    kirakaraShowService.setStageWindowVisible(true);
  }

  /// 热插拔：第二屏从无到有时自动开双屏（和启动时逻辑一致）。
  Future<void> _onStageDisplayHotPlugged() async {
    if (!mounted) return;
    // 投屏占用时不抢
    if (castService.isEnabled || castService.state != CastState.idle) return;
    await displayManager.openStageWindow(preview: false);
  }

  @override
  void dispose() {
    _displayLifecycle?.dispose();
    _androidSession?.dispose();
    _audienceOverlay.dispose();
    castService.dispose();
    if (Platform.isIOS && displayManager.mode == DisplayMode.dualScreen) {
      kirakaraShowService.setStageWindowVisible(false);
    }
    unawaited(kirakaraShowService.dispose());
    playedHistoryService.dispose();
    playbackService.disposeService();
    lanServer.stop();
    lanServer.qrImages.dispose();
    _slotManager.dispose();
    displayManager.dispose();
    settingsService
      ..removeListener(_applySettings)
      ..dispose();
    bilibiliAccountService.dispose();
    _assetCache.clear();
    _assetCache.dispose();
    _catalogClient.dispose();
    _localDb.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Kira Karaoke',
      theme: buildKirakaraTheme(),
      builder: !Platform.isAndroid
          ? (Platform.isIOS ? KiraDesignCanvas.fitNavigator : null)
          : (context, navigator) => KiraDesignCanvas.fitNavigator(
                context,
                CastPicture(
                  visible: _androidSession!.pictureInPicture,
                  playback: playbackService,
                  show: kirakaraShowService,
                  assets: _assetCache,
                  child: navigator!,
                ),
              ),
      home: ControllerShell(
        services: ControllerServices(
          searchService: searchService,
          queueService: queueService,
          playbackService: playbackService,
          playedHistoryService: playedHistoryService,
          assetCache: _assetCache,
          slotManager: _slotManager,
          settingsService: settingsService,
          bilibiliAccountService: bilibiliAccountService,
          displayManager: displayManager,
          kirakaraShowService: kirakaraShowService,
          castService: castService,
          lanServer: lanServer,
          stageRenderer: stageRenderer,
        ),
      ),
    );
  }
}
