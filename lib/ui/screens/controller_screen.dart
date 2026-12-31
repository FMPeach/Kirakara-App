import 'dart:async' show Timer, unawaited;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart'
    show Ticker, TickerCallback, TickerProvider;
import 'package:flutter/services.dart';

import '../../domain/announcement_text.dart';
import '../../domain/media_asset.dart';
import '../../domain/playback_state.dart';
import '../../domain/played_history_entry.dart';
import '../../domain/queue_item.dart';
import '../../domain/song.dart';
import '../../engine/stage_renderer.dart';
import '../../services/bilibili_account_service.dart';
import '../../services/cast_service.dart';
import '../../services/app_info_service.dart';
import '../../services/cast_diagnostics.dart';
import '../../services/dlna/dlna_device.dart';
import '../../services/display_manager.dart';
import '../../services/kirakara_show_service.dart';
import '../../services/lan_network_info.dart';
import '../../services/lan_server.dart';
import '../../services/native_window_service.dart';
import '../../services/playback_asset_cache.dart';
import '../../services/playback_service.dart';
import '../../services/played_history_service.dart';
import '../../services/playback_slot.dart';
import '../../services/playback_slot_manager.dart';
import '../../services/queue_service.dart';
import '../../services/search_service.dart';
import '../../services/settings_service.dart';
import '../browse/browse_mode.dart';
import '../controller/widgets/chunk_helper_button.dart';
import '../controller/widgets/version_settings_section.dart';
import '../theme/kirakara_theme.dart';
import '../theme/layout_tokens.dart';
import '../widgets/kira_design_canvas.dart';
import '../widgets/ktv_button.dart';
import 'browse_screen.dart';
import '../stage/stage_preview_host.dart';
import '../stage/fullscreen_preview.dart';
import '../stage/preview_info_overlay.dart';

part '../controller/widgets/top_bar.dart';
part '../controller/home/home_screen.dart';
part '../controller/widgets/bottom_bar.dart';
part '../controller/widgets/settings_dialog.dart';
part '../controller/widgets/dialog_widgets.dart';
part '../controller/widgets/queue_dialog.dart';
part '../controller/widgets/output_dialog.dart';

class ControllerScreen extends StatefulWidget {
  const ControllerScreen({
    super.key,
    required this.searchService,
    required this.queueService,
    required this.playbackService,
    required this.playedHistoryService,
    required this.assetCache,
    required this.slotManager,
    required this.settingsService,
    required this.bilibiliAccountService,
    required this.displayManager,
    required this.kirakaraShowService,
    required this.castService,
    required this.lanServer,
    required this.stageRenderer,
  });

  final SearchService searchService;
  final QueueService queueService;
  final PlaybackService playbackService;
  final PlayedHistoryService playedHistoryService;
  final PlaybackAssetCache assetCache;
  final PlaybackSlotManager slotManager;
  final SettingsService settingsService;
  final BilibiliAccountService bilibiliAccountService;
  final DisplayManager displayManager;
  final KirakaraShowService kirakaraShowService;
  final CastService castService;
  final LanServer lanServer;
  final StageRenderer stageRenderer;

  @override
  State<ControllerScreen> createState() => _ControllerScreenState();
}

class _ControllerScreenState extends State<ControllerScreen> {
  final NativeWindowService _nativeWindowService = const NativeWindowService();
  BrowseMode? _browseMode;
  String _browseInitialQuery = '';
  int _browseSerial = 0;
  bool _controllerFullscreen = false;
  final _previewKey = GlobalKey();
  final _controllerFocus = FocusNode();
  bool _previewFullscreen = false;
  bool _restoreWindow = false;
  Future<void> _windowTransition = Future.value();

  bool get _canExpand =>
      widget.displayManager.mode == DisplayMode.singleScreen &&
      !widget.castService.isEnabled &&
      widget.castService.state == CastState.idle;

  @override
  void initState() {
    super.initState();
    final diagnostics = widget.castService.diagnostics;
    if (diagnostics != null) {
      diagnostics.onReport = _showCastReport;
      final previous = diagnostics.recover();
      unawaited(const AppInfoService().version().then<void>(
          (version) => diagnostics.version = version,
          onError: (_) {}));
      if (previous != null) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _showCastReport(previous));
      }
    }
    _startLanServer();
    _loadControllerFullscreenState();
    widget.displayManager.addListener(_checkPreviewOutput);
    widget.castService.addListener(_checkPreviewOutput);
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(LanNetworkInfo.requestWifiNamePermission(_explainWifiName));
        }
      });
    }
  }

  @override
  void dispose() {
    widget.displayManager.removeListener(_checkPreviewOutput);
    widget.castService.removeListener(_checkPreviewOutput);
    _controllerFocus.dispose();
    super.dispose();
  }

  void _checkPreviewOutput() {
    if (_previewFullscreen && !_canExpand) _togglePreview();
  }

  void _togglePreview() {
    if (!_previewFullscreen && (!_canExpand || _browseMode != null)) return;
    setState(() => _previewFullscreen = !_previewFullscreen);
    if (!_previewFullscreen && ModalRoute.of(context)?.isCurrent == true) {
      _controllerFocus.requestFocus();
    }
    if (Platform.isWindows || Platform.isMacOS) {
      _windowTransition = _windowTransition.then((_) => _syncPreviewWindow());
    }
  }

  Future<void> _syncPreviewWindow() async {
    if (!mounted) return;
    try {
      if (_previewFullscreen && !_restoreWindow) {
        final wasFullscreen =
            await _nativeWindowService.isControllerFullscreen();
        if (!mounted || !_previewFullscreen) return;
        _controllerFullscreen = wasFullscreen;
        if (!wasFullscreen) {
          _restoreWindow =
              await _nativeWindowService.setControllerFullscreen(true);
        }
      } else if (!_previewFullscreen && _restoreWindow) {
        _restoreWindow = false;
        final restored =
            await _nativeWindowService.setControllerFullscreen(false);
        if (!restored && mounted) await _loadControllerFullscreenState();
      }
    } on PlatformException catch (error) {
      debugPrint('Preview window transition failed: $error');
    }
  }

  KeyEventResult _handlePreviewKey(FocusNode node, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (_browseMode != null ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if ((event.logicalKey == LogicalKeyboardKey.keyF && _canExpand) ||
        (event.logicalKey == LogicalKeyboardKey.escape && _previewFullscreen)) {
      if (event is KeyDownEvent) _togglePreview();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<bool> _explainWifiName() async {
    if (!mounted) return false;
    // A system toast can truncate the explanation to two lines on Android 12+.
    final notice = ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      behavior: SnackBarBehavior.floating,
      duration: Duration(seconds: 5),
      width: 1560,
      backgroundColor: KiraColors.surface3,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16))),
      content: Text(
        '为了在投屏时显示当前网络状态和 Wi-Fi 名称（SSID），Kirakara 需要精确定位权限。\n'
        '此权限仅用于读取当前网络信息，不获取你的地理位置，也不扫描附近的 Wi-Fi。\n'
        '拒绝后将显示“局域网连接”，投屏和点歌仍可正常使用。',
        textAlign: TextAlign.center,
        style: TextStyle(color: KiraColors.text, fontSize: 30, height: 1.4),
      ),
    ));
    await notice.closed;
    return mounted;
  }

  Future<void> _loadControllerFullscreenState() async {
    final fullscreen = await _nativeWindowService.isControllerFullscreen();
    if (!mounted) return;
    setState(() => _controllerFullscreen = fullscreen);
  }

  Future<void> _startLanServer() async {
    try {
      await widget.lanServer.start();
      if (!mounted) {
        return;
      }
      setState(() {});
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _controllerFocus,
      autofocus: true,
      onKeyEvent: _handlePreviewKey,
      child: _previewFullscreen ? _buildFullscreen() : _buildController(),
    );
  }

  Widget _buildFullscreen() {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _togglePreview();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: StagePreviewHost(
                  key: _previewKey,
                  playbackService: widget.playbackService,
                  stageRenderer: widget.stageRenderer,
                ),
              ),
            ),
            FullscreenPreview(
              playback: widget.playbackService,
              time: widget.kirakaraShowService.previewTime,
              onExit: _togglePreview,
              onQueue: _showQueueDialog,
              onQr: _showQrDialog,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildController() {
    return Scaffold(
      body: _controllerBody(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            color: KiraColors.bg,
            // A full-screen gaussian blur (large blurRadius) is very expensive
            // on low-end iGPUs (1130G7). Keep the flat backdrop and let each
            // panel repaint lazily instead of blurring the whole screen each
            // frame.
          ),
          child: Column(
            children: [
              // Each panel listens only to the services it actually needs, so
              // a high-frequency notification (playback tick / cast state /
              // buffering) can no longer rebuild the entire screen.
              ListenableBuilder(
                listenable: Listenable.merge([
                  widget.playbackService,
                  widget.castService,
                  widget.kirakaraShowService,
                  widget.settingsService,
                  widget.displayManager,
                ]),
                builder: (context, _) => _TopBar(
                  customAnnouncement: widget.settingsService.customAnnouncement,
                  playbackService: widget.playbackService,
                  isLoading: widget.kirakaraShowService.isLoading,
                  isBuffering: widget.kirakaraShowService.isBuffering,
                  showSearch: _browseMode == null,
                  controllerFullscreen: _controllerFullscreen,
                  isCasting: widget.castService.isCasting,
                  announcementMotion:
                      widget.displayManager.mode == DisplayMode.dualScreen
                          ? _AnnouncementMotion.lowMotionHardCut
                          : widget.castService.state != CastState.idle
                              ? _AnnouncementMotion.lowMotionFade
                              : _AnnouncementMotion.marquee,
                  onSearchTap: () => _runSearch(''),
                  onQr: _showQrDialog,
                  onSettings: _showSettingsDialog,
                  onFullscreen: _toggleControllerFullscreen,
                  onCast: _showCastDialog,
                ),
              ),
              Expanded(
                child: _browseMode == null
                    ? Padding(
                        padding: KiraLayout.pagePadding,
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: ListenableBuilder(
                                listenable: Listenable.merge([
                                  widget.playbackService,
                                  widget.castService,
                                  widget.displayManager,
                                ]),
                                builder: (context, _) => _LeftPane(
                                  previewKey: _previewKey,
                                  onExpand: _canExpand ? _togglePreview : null,
                                  playbackService: widget.playbackService,
                                  castService: widget.castService,
                                  stageRenderer: widget.stageRenderer,
                                  previewInfo: PreviewInfoOverlay(
                                    settingsService: widget.settingsService,
                                    qrImages: widget.lanServer.qrImages,
                                    onQrTap: _showQrDialog,
                                    time:
                                        widget.kirakaraShowService.previewTime,
                                    showTime: !widget.castService.isEnabled &&
                                        widget.castService.state ==
                                            CastState.idle,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: KiraLayout.sectionGap),
                            Expanded(
                              flex: 1,
                              child: _RightPane(
                                onPanel: _showPanel,
                              ),
                            ),
                          ],
                        ),
                      )
                    : BrowseScreen(
                        key: ValueKey(_browseSerial),
                        searchService: widget.searchService,
                        bilibiliAccountService: widget.bilibiliAccountService,
                        initialMode: _browseMode!,
                        initialQuery: _browseInitialQuery,
                        onExit: _closeBrowsePage,
                        onAddSong: _addSong,
                        onBumpSong: _bumpSong,
                      ),
              ),
              ListenableBuilder(
                listenable: Listenable.merge([
                  widget.playbackService,
                  widget.castService,
                  widget.queueService,
                ]),
                builder: (context, _) => _BottomBar(
                  playbackService: widget.playbackService,
                  queueService: widget.queueService,
                  castService: widget.castService,
                  onQueue: _showQueueDialog,
                  onAfterQueueChanged: () {
                    widget.playbackService.refreshUpNext();
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _controllerBody({required Widget child}) {
    // Desktop dialogs use window coordinates. On Android the whole navigator
    // is already inside the canvas, including its dialog routes.
    if (Platform.isIOS) {
      child = KiraDesignCanvas(
        child: MediaQuery.withNoTextScaling(child: child),
      );
    } else if (context.findAncestorWidgetOfExactType<KiraDesignCanvas>() ==
        null) {
      return KiraDesignCanvas(child: child);
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_browseMode != null) {
          _closeBrowsePage();
        } else {
          unawaited(_confirmExit());
        }
      },
      child: child,
    );
  }

  Future<void> _confirmExit() async {
    final exit = await _showControllerDialog<bool>(
      builder: (dialog) => _KiraDialog(
        title: '退出',
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '确定要退出Kirakara吗？',
              style: TextStyle(color: KiraColors.textSecondary, fontSize: 21),
            ),
            const SizedBox(height: 26),
            Row(
              children: [
                Expanded(
                  child: KtvIconButton(
                    icon: Icons.close,
                    label: '取消',
                    onPressed: () => Navigator.pop(dialog, false),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: KtvIconButton(
                    icon: Icons.exit_to_app,
                    label: '确定',
                    active: true,
                    onPressed: () => Navigator.pop(dialog, true),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || exit != true) return;
    // Explicit exit ends the receiver session, unlike leaving the controller.
    if (Platform.isAndroid && widget.castService.state != CastState.idle) {
      widget.playbackService.pause();
      await widget.castService
          .disableCastMode(showService: widget.kirakaraShowService);
    }
    if (mounted) await SystemNavigator.pop();
  }

  Future<void> _runSearch(String query) async {
    setState(() {
      _browseMode = BrowseMode.songs;
      _browseInitialQuery = query.trim();
      _browseSerial++;
    });
  }

  void _addSong(Song song) {
    if (widget.playbackService.state.currentItem == null) {
      _startSongAfterFrame(song);
    } else {
      widget.queueService.addSong(song);
      widget.playbackService.refreshUpNext();
    }
  }

  void _bumpSong(Song song) {
    if (widget.playbackService.state.currentItem == null) {
      _startSongAfterFrame(song);
    } else {
      widget.queueService.bumpToNext(song);
      widget.playbackService.refreshUpNext();
    }
  }

  void _startSongAfterFrame(Song song) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.playbackService.state.currentItem != null) return;
      widget.playbackService.setCurrentSong(song, startPlaying: true);
    });
  }

  void _showPanel(String title) {
    final mode = switch (title) {
      '歌名点歌' => BrowseMode.songs,
      '歌手点歌' => BrowseMode.artists,
      '分类点歌' => BrowseMode.categories,
      '外链点歌' => BrowseMode.externalLink,
      '排行榜' => BrowseMode.ranking,
      _ => null,
    };

    if (mode == null) {
      _showControllerDialog<void>(
        builder: (context) {
          return _KiraDialog(
            title: title,
            width: 500,
            child: Text(
              '$title 后续会接入对应的列表、排序和加入队列流程。',
              style: const TextStyle(
                color: KiraColors.muted,
                height: 1.6,
                fontWeight: FontWeight.w700,
              ),
            ),
          );
        },
      );
      return;
    }

    setState(() {
      _browseMode = mode;
      _browseInitialQuery = '';
      _browseSerial++;
    });
  }

  void _closeBrowsePage() {
    setState(() {
      _browseMode = null;
      _browseInitialQuery = '';
    });
  }

  _SlotProgress _slotProgressForSong(
    Song song,
    PlaybackSlot? activeSlot, {
    required bool isCurrent,
  }) {
    // 当前播放中且 active slot 匹配且有有效数据
    if (isCurrent &&
        activeSlot?.songId == song.id &&
        activeSlot!.downloadTotal > 0) {
      final slot = activeSlot;
      return _SlotProgress(
        state: slot.state,
        downloaded: slot.downloadedBytes,
        total: slot.downloadTotal,
        complete: slot.downloadComplete,
      );
    }
    // 从缓存获取进度
    final progress = widget.assetCache.songProgress(song);
    if (progress.complete) {
      return _SlotProgress(
        state: SlotState.ready,
        downloaded: progress.downloaded,
        total: progress.total,
        complete: true,
      );
    }
    if (progress.total > 0 || progress.downloaded > 0) {
      return _SlotProgress(
        state: SlotState.preparing,
        downloaded: progress.downloaded,
        total: progress.total,
        complete: false,
      );
    }
    return const _SlotProgress(
      state: SlotState.empty,
      downloaded: 0,
      total: 0,
      complete: false,
    );
  }

  void _retryQueueItem(QueueItem item) {
    widget.assetCache.resetFailuresForSong(item.song);
    widget.queueService.retry(item.id);
    if (widget.playbackService.state.currentItem == null) {
      widget.playbackService.next();
    } else {
      widget.playbackService.refreshUpNext();
    }
  }

  void _showQueueDialog() {
    _showControllerDialog<void>(
      builder: (context) => _QueueDialog(controller: this),
    );
  }

  void _requestHistorySong(PlayedHistoryEntry entry, {required bool bump}) {
    if (!mounted) return;
    try {
      final song = widget.playedHistoryService.songForEntry(entry);
      bump ? _bumpSong(song) : _addSong(song);
    } on StateError catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message.toString())),
      );
    }
  }

  void _showQrDialog() {
    _showControllerDialog<void>(
      builder: (context) => ListenableBuilder(
        listenable: widget.lanServer.qrImages,
        builder: (context, _) {
          final resource = widget.lanServer.qrImages;
          final uri = resource.endpoint;
          final image = resource.image;
          return _KiraDialog(
            title: '手机点歌',
            width: 430,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (image != null)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Image.memory(
                      image.pngBytes,
                      width: 210,
                      height: 210,
                      filterQuality: FilterQuality.none,
                    ),
                  )
                else
                  Container(
                    width: 210,
                    height: 210,
                    decoration: BoxDecoration(
                      color: KiraColors.surface2,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Center(
                      child: Icon(Icons.wifi_off,
                          size: 48, color: KiraColors.muted),
                    ),
                  ),
                const SizedBox(height: 18),
                Text(
                  uri?.toString() ?? '未检测到局域网 — 请检查网络设置',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: KiraColors.amber,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  '手机连接同一 WiFi / 局域网后扫码即可点歌',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: KiraColors.muted,
                    height: 1.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _toggleControllerFullscreen() {
    _windowTransition = _windowTransition.then((_) async {
      if (!mounted) return;
      try {
        final next = !await _nativeWindowService.isControllerFullscreen();
        final ok = await _nativeWindowService.setControllerFullscreen(next);
        if (ok && mounted) setState(() => _controllerFullscreen = next);
      } on PlatformException catch (error) {
        debugPrint('Controller window transition failed: $error');
      }
    });
  }

  void _showCastReport(CastReport report) {
    if (!mounted) return;
    unawaited(_showControllerDialog<void>(
        builder: (context) => AlertDialog(
              backgroundColor: KiraColors.surface,
              title: Text(report.title,
                  style: const TextStyle(color: KiraColors.cream)),
              content: SingleChildScrollView(
                  child: SelectableText(report.details,
                      style: const TextStyle(
                          color: KiraColors.text, fontSize: 15, height: 1.55))),
              actions: [
                TextButton(
                    onPressed: () => Clipboard.setData(ClipboardData(
                        text: '${report.title}\n${report.details}')),
                    child: const Text('复制诊断')),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭')),
              ],
            )));
  }

  bool _outputDialogOpen = false;

  Future<void> _showCastDialog() async {
    if (_outputDialogOpen) return;
    _outputDialogOpen = true;
    try {
      if (widget.displayManager.usesAppleDisplays) {
        unawaited(widget.displayManager.detectDisplays());
      }
      final dialog = _OutputDialog(
        displayManager: widget.displayManager,
        castService: widget.castService,
        onCastChanged: _setCastModeEnabled,
        onDisplaySelected: _selectStageDisplay,
        onCastDevicePressed: _toggleCastDevice,
      );
      await _showControllerDialog<void>(
        builder: (_) => Platform.isIOS
            ? PopScope<void>(
                onPopInvokedWithResult: (didPop, _) {
                  if (didPop && mounted && !widget.castService.isCasting) {
                    unawaited(widget.castService.disableCastMode());
                  }
                },
                child: dialog,
              )
            : dialog,
      );
    } finally {
      _outputDialogOpen = false;
    }
  }

  Future<void> _closeStageOutput() => widget.displayManager.closeStageWindow();

  Future<void> _selectStageDisplay(DisplayInfo? display) async {
    final manager = widget.displayManager;
    if (display == null) {
      await _closeStageOutput();
      return;
    }
    if (!manager.stageDisplays.any((d) => d.id == display.id)) return;
    if (widget.castService.isEnabled ||
        widget.castService.state != CastState.idle) {
      await widget.castService.disableCastMode(
        showService: widget.kirakaraShowService,
      );
      if (!mounted ||
          widget.castService.isEnabled ||
          widget.castService.state != CastState.idle) {
        return;
      }
    }
    await manager.openStageWindow(preview: false, displayId: display.id);
  }

  Future<void> _setCastModeEnabled(bool enabled) async {
    if (!enabled) {
      await widget.castService.disableCastMode(
        showService: widget.kirakaraShowService,
      );
      return;
    }
    final trace = widget.castService.diagnostics?.begin('switch');
    try {
      if (_hasStageOutput) {
        trace?.step('stage');
        await _closeStageOutput();
      }
      if (Platform.isIOS) {
        if (!mounted || _hasStageOutput) return;
        unawaited(widget.castService.startAirPlay(widget.kirakaraShowService));
        return;
      }
      // Discovery outlives the switch operation and owns its own journal.
      unawaited(widget.castService
          .enableCastMode()
          .catchError((Object error, StackTrace stack) {
        final search = widget.castService.diagnostics?.begin('search');
        search?.fail(error, stack);
        search?.close();
        if (search == null) debugPrintStack(stackTrace: stack);
      }));
    } catch (error, stack) {
      trace?.fail(error, stack);
      if (trace == null) rethrow;
    } finally {
      trace?.close();
    }
  }

  Future<void> _toggleCastDevice(DlnaDevice device) async {
    await widget.castService.connectToDevice(
      device,
      widget.kirakaraShowService,
      closeStage: _hasStageOutput ? _closeStageOutput : null,
    );
  }

  bool get _hasStageOutput =>
      widget.displayManager.mode != DisplayMode.singleScreen ||
      widget.displayManager.disconnectedStageDisplay != null;

  void _showSettingsDialog() {
    _showControllerDialog<void>(
      builder: (context) {
        return _SettingsDialog(
          settingsService: widget.settingsService,
          assetCache: widget.assetCache,
          lanServer: widget.lanServer,
        );
      },
    );
  }

  Future<T?> _showControllerDialog<T>({
    required WidgetBuilder builder,
  }) async {
    // Keep the route itself equivalent to showDialog, but retain it long
    // enough to await TransitionRoute.completed. showDialog's returned future
    // completes as soon as pop is requested, before the reverse transition and
    // modal barrier have actually left the Flutter surface.
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      builder: builder,
      barrierColor: DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
      themes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
    );
    final result = await navigator.push<T>(route);
    await route.completed;
    if (mounted) {
      final renderer = widget.stageRenderer;
      if (renderer is StagePreviewCompositionController) {
        await (renderer as StagePreviewCompositionController)
            .invalidatePreviewComposition();
      }
    }
    return result;
  }
}
