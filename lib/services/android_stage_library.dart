import 'dart:ffi';

import 'package:flutter/services.dart';

const androidStageLibraryName = 'libshow_host.so';

Future<String?> prepareAndroidShowFonts() async {
  try {
    return await const MethodChannel('kirakara/window')
        .invokeMethod<String>('prepareShowFonts');
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Keep JNI and Dart on the same Android linker namespace and Show instance.
Future<DynamicLibrary> openAndroidStage() async {
  const channel = MethodChannel('kirakara/stage_texture');
  final boot = await channel.invokeMapMethod<String, int>('ready');
  if (sizeOf<IntPtr>() != 8 || boot?['abi'] != 1) {
    throw UnsupportedError('Unsupported Android Show ABI');
  }
  final library = DynamicLibrary.open(androidStageLibraryName);
  final abi = library
      .lookupFunction<Int32 Function(), int Function()>('kirakara_android_abi');
  final instance = library.lookupFunction<Int64 Function(), int Function()>(
      'kirakara_android_instance');
  if (abi() != 1 || instance() == 0 || instance() != boot?['instance']) {
    throw StateError('Mismatched JNI and FFI Show sessions');
  }
  return library;
}
