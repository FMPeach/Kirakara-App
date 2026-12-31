import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

import 'native_window_service.dart';

enum DisplayMode {
  singleScreen,
  dualScreen,
  previewWindow,
}

class DisplayInfo {
  const DisplayInfo({
    required this.id,
    required this.name,
    required this.isPrimary,
    this.isMirrored = false,
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  final String id;
  final String name;
  final bool isPrimary;
  final bool isMirrored;
  final int left;
  final int top;
  final int width;
  final int height;

  bool get isValidStageTarget => width > 0 && height > 0;

  String get sizeLabel => '${width}x$height';

  static DisplayInfo primaryFallback() {
    return const DisplayInfo(
      id: 'primary',
      name: '主控屏',
      isPrimary: true,
      left: 0,
      top: 0,
      width: 1920,
      height: 1080,
    );
  }

  static DisplayInfo fromNativeMap(Map<String, Object?> map, int index) {
    int readInt(String key, int fallback) {
      final value = map[key];
      if (value is int) return value;
      if (value is num) return value.round();
      return fallback;
    }

    final rawId = map['id']?.toString();
    final rawName = map['name']?.toString();
    final isPrimary = map['isPrimary'] == true;
    return DisplayInfo(
      id: rawId == null || rawId.isEmpty ? 'display-$index' : rawId,
      name: rawName == null || rawName.isEmpty
          ? (isPrimary ? '主控屏' : '显示器 $index')
          : rawName,
      isPrimary: isPrimary,
      isMirrored: map['isMirrored'] == true,
      left: readInt('left', 0),
      top: readInt('top', 0),
      width: readInt('width', 0),
      height: readInt('height', 0),
    );
  }
}

class DisplayManager extends ChangeNotifier {
  DisplayManager({
    NativeWindowService nativeWindowService = const NativeWindowService(),
    this.supportsIndependentStage = true,
  })  : _nativeWindowService = nativeWindowService,
        _displays = [DisplayInfo.primaryFallback()];

  final NativeWindowService _nativeWindowService;
  final bool supportsIndependentStage;

  List<DisplayInfo> _displays;
  DisplayMode _mode = DisplayMode.singleScreen;
  bool _stagePreviewVisible = false;
  String? _selectedStageDisplayId;
  DisplayInfo? _disconnectedStageDisplay;
  bool _autoOpenMac = true;

  // ── 热插拔检测 ─────────────────────────────────────────────────
  Timer? _hotPlugDebounce;
  int _detectionGeneration = 0;
  bool _listening = false;

  /// 第二屏从无到有时触发（热插拔插入后自动开双屏）。
  VoidCallback? onStageDisplayAttached;

  List<DisplayInfo> get displays => List.unmodifiable(_displays);
  List<DisplayInfo> get stageDisplays => List.unmodifiable(_displays.where(
        (display) =>
            !display.isPrimary && (Platform.isIOS || !display.isMirrored),
      ));
  bool get usesAppleDisplays => Platform.isMacOS || Platform.isIOS;
  bool get requiresStageSelection =>
      usesAppleDisplays && stageDisplays.length > 1;
  DisplayMode get mode => _mode;
  bool get hasPhysicalStageDisplay => stageDisplays.isNotEmpty;
  bool get stagePreviewVisible => _stagePreviewVisible;
  DisplayInfo? get disconnectedStageDisplay => _disconnectedStageDisplay;
  DisplayInfo get controllerDisplay => _displays.firstWhere(
        (display) => display.isPrimary,
        orElse: () => _displays.first,
      );
  DisplayInfo? get stageDisplay {
    final candidates = stageDisplays;
    for (final display in candidates) {
      if (display.id == _selectedStageDisplayId) return display;
    }
    return _disconnectedStageDisplay == null ? candidates.firstOrNull : null;
  }

  Future<void> detectDisplays() async {
    if (!supportsIndependentStage) return;
    final generation = ++_detectionGeneration;
    final List<Map<String, Object?>> nativeDisplays;
    try {
      nativeDisplays = await _nativeWindowService.getDisplays();
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      debugPrint('Display detection failed: $error');
      return;
    }
    if (generation != _detectionGeneration) return;
    final previous = stageDisplay;
    final displays = <DisplayInfo>[];
    for (var i = 0; i < nativeDisplays.length; i++) {
      final raw = nativeDisplays[i];
      if (Platform.isIOS &&
          raw['isPrimary'] != true &&
          !_isAudienceScene(raw, nativeDisplays)) {
        continue;
      }
      final display = DisplayInfo.fromNativeMap(raw, i + 1);
      if (display.isValidStageTarget) displays.add(display);
    }
    _displays = displays.isEmpty ? [DisplayInfo.primaryFallback()] : displays;
    final candidates = stageDisplays;
    if (!candidates.any((display) => display.id == _selectedStageDisplayId)) {
      if (_mode == DisplayMode.dualScreen &&
          (usesAppleDisplays || candidates.isEmpty)) {
        if (usesAppleDisplays) _disconnectedStageDisplay = previous;
        _mode = DisplayMode.singleScreen;
      }
      if (_disconnectedStageDisplay == null) {
        _selectedStageDisplayId = candidates.firstOrNull?.id;
      }
    }
    notifyListeners();
    final autoOpen = !usesAppleDisplays ||
        (Platform.isMacOS && _autoOpenMac && !requiresStageSelection);
    if ((autoOpen || _disconnectedStageDisplay != null) &&
        _mode == DisplayMode.singleScreen &&
        previous == null &&
        stageDisplay != null) {
      onStageDisplayAttached?.call();
    }
  }

  bool _isAudienceScene(
    Map<String, Object?> scene,
    List<Map<String, Object?>> displays,
  ) {
    final id = scene['id'];
    final token = scene['left'];
    if (scene['isPrimary'] != false ||
        id is! String ||
        id.isEmpty ||
        token is! int ||
        token < 0 ||
        token.bitLength > 31) {
      return false;
    }
    return !displays.any((other) =>
        !identical(other, scene) &&
        (other['id'] == id ||
            (other['isPrimary'] == false && other['left'] == token)));
  }

  void selectStageDisplay(String displayId) {
    for (final display in stageDisplays) {
      if (display.id != displayId) continue;
      if (_selectedStageDisplayId == display.id) return;
      _disconnectedStageDisplay = null;
      _selectedStageDisplayId = display.id;
      notifyListeners();
      return;
    }
  }

  Future<void> openStageWindow({bool preview = true, String? displayId}) async {
    if (!supportsIndependentStage) return;
    if (!preview) {
      final target = displayId ?? stageDisplay?.id;
      if (!stageDisplays.any((display) => display.id == target)) return;
      _selectedStageDisplayId = target;
    }
    _disconnectedStageDisplay = null;
    _stagePreviewVisible = preview;
    _mode = preview ? DisplayMode.previewWindow : DisplayMode.dualScreen;
    notifyListeners();
  }

  Future<void> closeStageWindow() async {
    _disconnectedStageDisplay = null;
    _autoOpenMac = false;
    _stagePreviewVisible = false;
    _mode = DisplayMode.singleScreen;
    notifyListeners();
  }

  Future<void> savePreference(DisplayMode mode) async {
    if (!supportsIndependentStage) return;
    if (Platform.isIOS) {
      if (mode == DisplayMode.singleScreen) return closeStageWindow();
      return openStageWindow(preview: mode == DisplayMode.previewWindow);
    }
    _mode = mode;
    notifyListeners();
  }

  // ── 热插拔 ──────────────────────────────────────────────────────

  /// 启动显示器热插拔监听。应在 App 初始化后调用一次。
  void startHotPlugDetection() {
    if (!supportsIndependentStage || _listening) return;
    _listening = true;
    _nativeWindowService.setDisplayChangeHandler(
      _onNativeDisplayChange,
      onControllerDisconnect: () {
        _detectionGeneration++;
        _displays = [DisplayInfo.primaryFallback()];
        unawaited(closeStageWindow());
      },
    );
  }

  void _onNativeDisplayChange() {
    if (Platform.isIOS) {
      unawaited(detectDisplays());
      return;
    }
    // WM_DISPLAYCHANGE 可能连续触发多次（分辨率协商过程），debounce 800ms
    _hotPlugDebounce?.cancel();
    _hotPlugDebounce = Timer(const Duration(milliseconds: 800), () {
      // 第二屏从无到有 → 通知 App 自动开双屏
      unawaited(detectDisplays());
    });
  }

  @override
  void dispose() {
    _detectionGeneration++;
    if (_listening) _nativeWindowService.clearDisplayChangeHandler();
    _hotPlugDebounce?.cancel();
    super.dispose();
  }
}
