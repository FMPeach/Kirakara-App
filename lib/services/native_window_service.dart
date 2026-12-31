import 'dart:io';

import 'package:flutter/services.dart';

class NativeWindowService {
  const NativeWindowService({
    this.channel = const MethodChannel('kirakara/window'),
    this.stageHostHandle = 0,
  });

  static const airPlayRoutePickerViewType = 'kirakara/airplay_route_picker';

  final MethodChannel channel;
  final int stageHostHandle;

  /// 注册显示器热插拔回调。
  /// C++ 端收到 WM_DISPLAYCHANGE 后通过 MethodChannel 调用 "onDisplayChange"。
  void setDisplayChangeHandler(
    VoidCallback callback, {
    VoidCallback? onControllerDisconnect,
  }) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onDisplayChange') {
        callback();
      } else if (call.method == 'onControllerDisconnect') {
        onControllerDisconnect?.call();
      }
      return null;
    });
  }

  void clearDisplayChangeHandler() {
    channel.setMethodCallHandler(null);
  }

  Future<int?> getFlutterViewHandle() async {
    if (!Platform.isWindows) return null;
    final handle = await channel.invokeMethod<int>('getFlutterViewHandle');
    if (handle == null || handle == 0) return null;
    return handle;
  }

  Future<List<Map<String, Object?>>> getDisplays() async {
    if (Platform.isIOS) {
      final displays = await channel.invokeMethod<List<Object?>>(
        'getDisplays',
        {'hostHandle': stageHostHandle},
      );
      return [
        for (final display in displays ?? const [])
          if (display is Map<Object?, Object?>) display.cast<String, Object?>(),
      ];
    }
    if (!Platform.isWindows && !Platform.isMacOS) return const [];
    final raw = await channel.invokeMethod<List<Object?>>('getDisplays');
    if (raw == null) return const [];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map((display) => display.map(
              (key, value) => MapEntry(key.toString(), value),
            ))
        .toList(growable: false);
  }

  Future<bool> isControllerFullscreen() async {
    if (!Platform.isWindows && !Platform.isMacOS) return false;
    return await channel.invokeMethod<bool>('isControllerFullscreen') ?? false;
  }

  Future<bool> setControllerFullscreen(bool fullscreen) async {
    if (!Platform.isWindows && !Platform.isMacOS) return false;
    return await channel.invokeMethod<bool>(
          'setControllerFullscreen',
          fullscreen,
        ) ??
        false;
  }
}
