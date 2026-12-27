import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

const _labels = {
  'switch': '开启无线投屏',
  'stage': '关闭实体双屏',
  'search': '搜索设备',
  'connect': '选择设备',
  'stopOld': '停止旧会话',
  'ffi': '调用 Show',
  'returned': '原生启动返回',
  'port': '获取投屏端口',
  'prepareRenderer': '准备 DLNA 设备',
  'uri': '设置 DLNA 地址',
  'play': '请求播放',
  'live': '投屏运行中',
  'encoderStopped': '本机投屏输出已停止',
  'rendererStopped': '接收端已停止播放',
  'rendererOffline': '接收端连接超时或断开',
  'monitor': '读取本机投屏状态',
  'stop': '停止投屏',
  'manual': '手动添加设备',
  'start': '启动投屏',
  'rollback': '回滚',
  'lease': '申请输出',
  'init': '初始化',
  'device': '创建设备',
  'probe': '检测显卡能力',
  'decoder': '启动解码器',
  'nv12': 'NV12 初始化',
  'video': '启动 H.264',
  'audio': '启动 AAC',
  'audioGate': '切换本机音频输出',
  'activate': '激活编码器',
  'manager': '创建并绑定 DXGI 设备管理器',
  'configure': '配置编码器',
  'input': 'ProcessInput',
  'ProcessOutput': 'ProcessOutput',
  'MFTEnumEx': 'MFTEnumEx',
  'output': '首个编码输出',
  'listen': 'HTTP 监听',
  'socket': 'socket',
  'bind': 'bind',
  'select': 'select',
  'WSAStartup': 'WSAStartup',
  'getsockname': 'getsockname',
  'accept': 'accept',
  'ioctlsocket': 'ioctlsocket',
  'thread': '编码线程',
  'loop': '投屏线程',
  'command': '投屏任务',
};

class CastReport {
  const CastReport(this.title, this.details);
  final String title, details;
}

class CastDiagnostics {
  CastDiagnostics({Directory? directory})
      : directory = directory ?? _localDirectory();

  static Directory? _localDirectory() {
    final base = Platform.environment['LOCALAPPDATA'];
    return Platform.isWindows && base != null && base.isNotEmpty
        ? Directory('$base/Kirakara/CastDiagnostics')
        : null;
  }

  final Directory? directory;
  final _open = <CastOperation>{};
  String version = '';
  void Function(CastReport report)? onReport;
  (Object, StackTrace)? lastFailure;

  CastOperation begin(String action) {
    final op = CastOperation._(this, action);
    _open.add(op);
    op.step(action);
    return op;
  }

  void close() {
    onReport = null;
    for (final operation in _open.toList()) {
      operation.close();
    }
  }

  // A live writer holds an exclusive byte beyond the journal. A process exit
  // releases it automatically, even after a fast fail. Never consume live IDs.
  CastReport? recover() {
    final dir = directory;
    if (dir == null) return null;
    CastReport? newest;
    int best = 0;
    try {
      if (!dir.existsSync()) return null;
      for (final file in dir.listSync(followLinks: false).whereType<File>()) {
        final id = RegExp(r'[/\\]([0-9A-F]{16})\.app$')
            .firstMatch(file.path)
            ?.group(1);
        if (id == null) continue;
        RandomAccessFile? reader;
        bool locked = false;
        try {
          reader = file.openSync(mode: FileMode.append);
          reader.lockSync(FileLock.exclusive, 1048576, 1048577);
          locked = true;
          if (file.lengthSync() > 32768) continue;
          final lines = file.readAsStringSync().split('\n')..removeLast();
          if (lines.isEmpty || lines.last == 'done') continue;
          final data = jsonDecode(lines.last) as Map<String, dynamic>;
          final time = data['time'] as int;
          final action = data['action'] as String;
          final step = data['step'] as String;
          if (!_labels.containsKey(action) || !_labels.containsKey(step)) {
            continue;
          }
          final rank = time + (action == 'search' ? 0 : 1 << 52);
          if (rank > best) {
            newest = _report(
                file, id, action, step, data['version'] as String, time,
                previous: true);
            best = rank;
          }
        } catch (_) {
          // Locked, malformed or not writable.
        } finally {
          if (locked) {
            _finish(reader, file);
          } else {
            try {
              reader?.closeSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return newest;
  }
}

void _finish(RandomAccessFile? handle, File? file) {
  if (handle == null || file == null) return;
  try {
    handle.writeStringSync('\ndone\n');
    handle.flushSync();
  } catch (_) {}
  try {
    handle.closeSync();
  } catch (_) {}
  try {
    File('${file.path.substring(0, file.path.length - 4)}.show').deleteSync();
  } catch (_) {}
  try {
    file.deleteSync();
  } catch (_) {}
}

class CastOperation {
  CastOperation._(this.owner, this.action);
  final CastDiagnostics owner;
  final String action;
  final int time = DateTime.now().millisecondsSinceEpoch;
  final int id = (pid << 32) | Random().nextInt(1 << 32);
  String get key => id.toRadixString(16).toUpperCase().padLeft(16, '0');
  String _step = '';
  RandomAccessFile? _handle;
  File? _file;
  bool _closed = false;
  // Never ask Show to start a sidecar without a recoverable App journal.
  int get nativeId => _handle == null || _closed ? 0 : id;
  static CastOperation? get current =>
      Zone.current[CastOperation] as CastOperation?;
  Future<void> track(Future<void> Function() run) =>
      runZoned(run, zoneValues: {CastOperation: this});

  void step(String value) {
    if (_closed || _step == value) return;
    _step = value;
    final dir = owner.directory;
    if (dir == null) return;
    try {
      if (_file == null) {
        dir.createSync(recursive: true);
        final file = File('${dir.path}/$key.app')..createSync(exclusive: true);
        _file = file;
        _handle = file.openSync(mode: FileMode.append);
        _handle!.lockSync(FileLock.exclusive, 1048576, 1048577);
      }
      _handle?.writeStringSync('${jsonEncode({
            'action': action,
            'step': value,
            'version': owner.version,
            'time': time
          })}\n');
      _handle?.flushSync();
    } catch (_) {
      _finish(_handle, _file);
      _handle = null;
    }
  }

  void fail(Object error, StackTrace stack) {
    if (_closed) return;
    owner.lastFailure = (error, stack);
    try {
      final report = _report(_file, key, action, _step, owner.version, time,
          error: error);
      owner.onReport?.call(report);
    } catch (_) {
      // An unavailable UI must not interrupt rollback or replace the cause.
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    owner._open.remove(this);
    _finish(_handle, _file);
  }
}

CastReport _report(
    File? file, String id, String action, String step, String version, int time,
    {bool previous = false, Object? error}) {
  const parts = {
    'host': 'Show',
    'worker': '投屏',
    'h264': 'H.264',
    'aac': 'AAC',
    'http': 'HTTP'
  };
  final info = <String, String>{}, pending = <String, String>{};
  String? done, first, last;
  var detailedFailure = false;
  if (file != null) {
    try {
      final native =
          File('${file.path.substring(0, file.path.length - 4)}.show');
      if (native.lengthSync() <= 80000) {
        final lines = native.readAsStringSync().split('\n')..removeLast();
        for (final line in lines) {
          final fields = line.trimRight().split('|');
          if (fields.length != 4) continue;
          final [part, api, status, value] = fields;
          if (!parts.containsKey(part)) continue;
          if (status == 'info') {
            if (api == 'profile' &&
                RegExp(r'^\d{3,4}x\d{3,4}@\d{2} (direct|readback|software)$')
                    .hasMatch(value)) {
              info[api] = value
                  .replaceFirst('direct', '硬编直通')
                  .replaceFirst('readback', '硬编回读')
                  .replaceFirst('software', '软编');
              info.remove('mft');
              // A rejected encoder may have been waiting for its first frame.
              // It is already stopped by the time another profile starts.
              pending.remove('h264');
              pending.remove('aac');
              detailedFailure = false;
            }
            if (api == 'mft') info.remove('mft');
            if (api == 'ids' &&
                RegExp(r'^[0-9A-F]{4}:[0-9A-F]{4}$').hasMatch(value))
              info[api] = value;
            if (api == 'build' &&
                RegExp(r'^[A-Za-z]{3} [ \d]\d \d{4} \d\d:\d\d:\d\d$')
                    .hasMatch(value)) info[api] = value;
            if ((api == 'gpu' || api == 'mft') &&
                RegExp(r'^[a-zA-Z0-9 ()_+.,-]{1,95}$').hasMatch(value) &&
                !RegExp(r'\d+\.\d+\.\d+\.\d+|token|password|https?',
                        caseSensitive: false)
                    .hasMatch(value)) info[api] = value;
            continue;
          }
          if (!_labels.containsKey(api)) continue;
          final name = '${parts[part]} ${_labels[api]}';
          if (status == 'enter') {
            pending.remove(part);
            pending[part] = name;
            continue;
          }
          if (pending[part] == name) pending.remove(part);
          if (status == 'ok') {
            done = name;
            continue;
          }
          if (!const {'fail', 'exception', 'hr', 'wsa', 'win32'}
              .contains(status)) continue;
          pending.remove(part);
          if (part == 'worker' && api == 'video') pending.remove('h264');
          if (part == 'worker' && api == 'audio') pending.remove('aac');
          // Outer tasks report the same failure once more during rollback.
          // Keep the API and error code from the current attempt.
          if (detailedFailure &&
              ((part == 'host' && api == 'start' && status == 'fail') ||
                  (part == 'worker' &&
                      (api == 'video' || api == 'audio') &&
                      status == 'fail') ||
                  (api == 'thread' && status == 'hr'))) {
            continue;
          }
          final code =
              RegExp(r'^0x[0-9A-F]{8}$').hasMatch(value) ? value : '未知';
          final kind = switch (status) {
            'exception' => 'C++ 异常',
            'hr' => 'HRESULT $code',
            'wsa' => 'Winsock $code',
            'win32' => 'Win32 $code',
            _ => '返回失败（代码未知）',
          };
          final profile = info['profile'];
          final failure = profile == null
              ? '$name · $kind'
              : '$name · $kind（$profile）';
          detailedFailure = true;
          first ??= failure;
          last = failure;
        }
      }
    } catch (_) {}
  }
  final app = RegExp(r'^v?\d+\.\d+\.\d+( (Beta|Alpha))?$').hasMatch(version)
      ? version
      : '未取得';
  final stamp = DateTime.fromMillisecondsSinceEpoch(time)
      .toLocal()
      .toString()
      .split('.')
      .first;
  return CastReport(
      previous ? '上次投屏操作未正常结束' : '投屏操作失败',
      [
        '操作 #${id.substring(10)}　${_labels[action]}　$stamp',
        'App 阶段　${_labels[step]}',
        if (error != null) '错误类型　${switch (error) {
          TimeoutException() => '请求超时',
          SocketException() => '网络连接失败',
          HttpException() => 'HTTP 请求失败',
          FormatException() => '数据格式错误',
          StateError() => '操作未完成',
          _ => '操作异常',
        }}',
        '最后完成　${done ?? '未取得'}',
        if (pending.isNotEmpty) '尚未返回　${pending.values.toList().reversed.join(' · ')}',
        if (first != null) '首次失败　$first',
        if (last != null && last != first) '最终失败　$last',
        if (first == null) '异常代码　未取得',
        '输出档位　${info['profile'] ?? '未取得'}',
        '显卡　${info['gpu'] ?? '未取得'} ${info['ids'] ?? ''}',
        '编码器　${info['mft'] ?? '未取得'}',
        'App / Show　$app / ${info['build'] ?? '未取得'}',
      ].join('\n'));
}
