import 'dart:io';

import 'package:flutter/services.dart';

class LanNetworkInfo {
  const LanNetworkInfo({required this.name, required this.wifi});
  static const _channel = MethodChannel('kirakara/window');
  static const fallbackName = '局域网连接';

  final String name;
  final bool wifi;

  static Future<void> requestWifiNamePermission(
      Future<bool> Function() explain) async {
    try {
      if (await _channel.invokeMethod<bool>('shouldRequestWifiName') == true &&
          await explain()) {
        await _channel.invokeMethod<void>('requestWifiName');
      }
    } on MissingPluginException {
      return;
    } on PlatformException {
      // SSID access is optional for both casting and ordering.
      return;
    }
  }

  static Future<LanNetworkInfo?> read(String address) async {
    if (!Platform.isWindows && !Platform.isMacOS && !Platform.isAndroid) {
      return null;
    }
    try {
      final value = await _channel.invokeMapMethod<String, Object?>(
          'getLanNetworkInfo', address);
      final name = value?['name'];
      final wifi = value?['wifi'] == true;
      if (name is! String || name.trim().isEmpty) {
        return wifi
            ? const LanNetworkInfo(name: fallbackName, wifi: true)
            : null;
      }
      return LanNetworkInfo(name: name.trim(), wifi: wifi);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
