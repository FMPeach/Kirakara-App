// Flutter build step shared by Gradle and Xcode. Only the verified library is staged.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

Map<String, dynamic> _read(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

void _require(bool valid, String message) {
  if (!valid) throw FormatException(message);
}

String _hostFile(String root, String target) {
  final (platform, field, variable) = switch (target) {
    'android-arm64-v8a' => ('android', 'showHostSo', 'KIRAKARA_SHOW_HOST_SO'),
    'macos-arm64' => ('macos', 'showHostDylib', 'KIRAKARA_SHOW_HOST_DYLIB'),
    _ => throw FormatException('Unsupported Show target: $target'),
  };
  final override = Platform.environment[variable];
  if (override != null && override.isNotEmpty) return override;
  final config = p.join(root, 'config', 'kirakara.local.json');
  if (File(config).existsSync()) {
    final settings = _read(config);
    _require(settings['schemaVersion'] == 1, 'Invalid kirakara.local.json');
    final path = settings[platform]?[field] as String?;
    if (path != null && path.isNotEmpty) return path;
  }
  throw FormatException('Build or download Show $target first. Set $variable '
      'or $platform.$field in config/kirakara.local.json to the library file.');
}

void _checkAndroid(ByteData data) {
  int u16(int at) => data.getUint16(at, Endian.little);
  int u32(int at) => data.getUint32(at, Endian.little);
  int u64(int at) => data.getUint64(at, Endian.little);

  _require(
      data.lengthInBytes >= 64 &&
          data.getUint32(0) == 0x7f454c46 &&
          data.getUint8(4) == 2 &&
          data.getUint8(5) == 1 &&
          u16(16) == 3 &&
          u16(18) == 183,
      'Expected an arm64 ELF shared library');
  final table = u64(32);
  final count = u16(56);
  _require(
      u16(54) == 56 && table >= 64 && table + count * 56 <= data.lengthInBytes,
      'Invalid ELF program headers');
  var executable = false;
  var android = false;
  for (var i = 0; i < count; i++) {
    final ph = table + i * 56;
    final type = u32(ph);
    final offset = u64(ph + 8);
    final size = u64(ph + 32);
    final end = offset + size;
    _require(
        offset >= 0 && size >= 0 && end >= offset && end <= data.lengthInBytes,
        'Invalid ELF segment');
    if (type == 1) {
      // PT_LOAD
      final alignment = u64(ph + 48);
      _require(
          alignment >= 16384 &&
              (alignment & (alignment - 1)) == 0 &&
              (u64(ph + 16) - offset) % alignment == 0,
          'Show requires 16 KiB ELF alignment');
      if (u32(ph + 4).isOdd && size > 0) executable = true;
    } else if (type == 4) {
      // PT_NOTE: the NDK records the minimum API here.
      for (var note = offset; note + 12 <= end;) {
        final name = u32(note);
        final length = u32(note + 4);
        final desc = note + 12 + ((name + 3) & ~3);
        _require(desc + length <= end, 'Invalid ELF note');
        if (name == 8 &&
            u32(note + 8) == 1 &&
            length >= 4 &&
            data.getUint64(note + 12) == 0x416e64726f696400) {
          // Android\0
          android = u32(desc) > 0 && u32(desc) <= 29;
        }
        note = desc + ((length + 3) & ~3);
      }
    }
  }
  _require(executable && android,
      'Expected an Android library compatible with API 29');
}

void main(List<String> args) {
  try {
    final root = File.fromUri(Platform.script).parent.parent.path;
    final target = args[0];
    final path = p.normalize(p.join(root, _hostFile(root, target)));
    final show =
        _read(p.join(root, 'config', 'actions-dependencies.json'))['show'];
    final entry = show['targets'][target]['entryPoint'] as String;
    _require(
        p.basename(path) == entry, 'Specify the full path to $entry: $path');
    final manifest = p.join(p.dirname(path), 'component-manifest.json');
    for (final file in [path, manifest]) {
      _require(
          FileSystemEntity.typeSync(file, followLinks: false) ==
              FileSystemEntityType.file,
          'Missing $file. Build or download the Show $target artifact. '
          'Keep $entry and component-manifest.json together.');
    }
    final meta = _read(manifest);
    final files = meta['files'];
    _require(
        meta['schemaVersion'] == 1 &&
            meta['component'] == 'show' &&
            meta['target'] == target &&
            meta['entryPoint'] == entry &&
            meta['source']?['repository'] == show['repository'] &&
            RegExp(r'^[a-fA-F0-9]{40}$')
                .hasMatch(meta['source']['commit'] ?? '') &&
            RegExp(r'^(local|[1-9]\d*)$')
                .hasMatch(meta['build']?['runId'].toString() ?? '') &&
            RegExp(r'^[1-9]\d*$')
                .hasMatch(meta['build']?['runAttempt'].toString() ?? '') &&
            files is List &&
            files.length == 1 &&
            files.single['path'] == entry,
        'Invalid Show component for $target: $manifest');
    final bytes = File(path).readAsBytesSync();
    _require(
        bytes.length == files.single['size'] &&
            sha256.convert(bytes).toString() ==
                files.single['sha256'].toString().toLowerCase(),
        'Show size or SHA-256 mismatch: $path');
    final data = ByteData.sublistView(bytes);
    if (target == 'android-arm64-v8a') {
      _checkAndroid(data);
    } else {
      _require(
          bytes.length >= 32 &&
              data.getUint32(0, Endian.little) == 0xfeedfacf &&
              data.getUint32(4, Endian.little) == 0x0100000c &&
              data.getUint32(12, Endian.little) == 6,
          'Expected a macOS arm64 dylib');
    }
    final output = File(p.join(args[1], entry));
    output.parent.createSync(recursive: true);
    output.writeAsBytesSync(bytes);
    stdout.writeln('Show $target: $path');
  } catch (error) {
    stderr.writeln('Cannot prepare Show: $error');
    exitCode = 1;
  }
}
