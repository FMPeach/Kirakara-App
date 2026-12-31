import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'dlna/dlna_control_point.dart';
import 'cast_diagnostics.dart';
import 'dlna/dlna_device.dart';
import 'dlna/dlna_discovery_service.dart';
import 'kirakara_show_service.dart';
import 'lan_address_resolver.dart';

enum CastState {
  idle,
  searching,
  casting,
}

class CastService extends ChangeNotifier {
  CastService({
    DlnaDiscoveryService? discoveryService,
    DlnaControlPoint? controlPoint,
    Duration receiverMonitorInterval = const Duration(seconds: 2),
    int receiverFailureThreshold = 3,
    int receiverStoppedThreshold = 2,
  })  : _discoveryService = discoveryService ??
            DlnaDiscoveryService(logger: (message) => debugPrint(message)),
        _controlPoint = controlPoint ?? const DlnaControlPoint(),
        _receiverMonitorInterval = receiverMonitorInterval,
        _receiverFailureThreshold = receiverFailureThreshold,
        _receiverStoppedThreshold = receiverStoppedThreshold {
    assert(receiverMonitorInterval > Duration.zero);
    assert(receiverFailureThreshold > 0);
    assert(receiverStoppedThreshold > 0);
  }

  final DlnaDiscoveryService _discoveryService;
  final DlnaControlPoint _controlPoint;
  final Duration _receiverMonitorInterval;
  final int _receiverFailureThreshold;
  final int _receiverStoppedThreshold;

  bool _isEnabled = false;
  bool _isDiscovering = false;
  CastState _state = CastState.idle;
  List<DlnaDevice> _devices = const [];
  List<DlnaDevice> _manualDevices = const [];
  DlnaDevice? _activeDevice;
  String? _targetName;
  KirakaraShowService? _activeShowService;
  String? _mpegTsUrl;
  String? _lastError;
  int _discoveryGeneration = 0;
  int _sessionGeneration = 0;
  Timer? _receiverMonitor;
  bool _receiverPollInFlight = false;
  int _receiverPollFailures = 0;
  int _receiverStoppedPolls = 0;
  bool _receiverSupportsPolling = true;
  CastDiagnostics? diagnostics;
  CastOperation? _discoveryTrace;
  CastOperation? _connectingTrace;
  CastOperation? _liveTrace;

  Future<void> _multicast(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await const MethodChannel('kirakara/android_session')
          .invokeMethod<bool>('multicast', enabled);
    } on PlatformException catch (error) {
      debugPrint('SSDP multicast unavailable: $error');
    } on MissingPluginException {
      // The activity may already be gone.
    }
  }

  void _cancelDiscovery() {
    _discoveryGeneration++;
    _discoveryTrace?.close();
    _discoveryTrace = null;
    _discoveryService.cancelDiscovery();
    if (_isDiscovering && Platform.isAndroid) unawaited(_multicast(false));
    _isDiscovering = false;
  }

  bool get isEnabled => _isEnabled;
  bool get isDiscovering => _isDiscovering;
  CastState get state => _state;
  List<DlnaDevice> get devices => List.unmodifiable(_devices);
  DlnaDevice? get activeDevice => _activeDevice;
  String? get targetName => _targetName;
  bool get isCasting => _state == CastState.casting;
  String? get mpegTsUrl => _mpegTsUrl;
  String? get lastError => _lastError;

  static const _airPlay = MethodChannel('kirakara/airplay');
  Timer? _airPlayTimeout;
  int? _airPlayPlayerGeneration;
  Future<void>? _airPlayStop;

  Future<String?> _wifiAddress() async {
    final addresses = await LanAddressResolver.detectIpv4Candidates().timeout(
      const Duration(seconds: 3),
      onTimeout: () => const [],
    );
    return addresses
        .where((candidate) => candidate.interfaceName == 'en0')
        .firstOrNull
        ?.address;
  }

  Future<void> startAirPlay(KirakaraShowService showService) async {
    if (!Platform.isIOS || _isEnabled) return;
    final generation = ++_sessionGeneration;
    _isEnabled = true;
    _lastError = null;
    _airPlayTimeout = Timer(const Duration(seconds: 60), () {
      if (generation == _sessionGeneration) {
        unawaited(_stopAirPlay('AirPlay 连接超时，请重新选择设备'));
      }
    });
    notifyListeners();
    try {
      final address = await _wifiAddress();
      if (generation != _sessionGeneration) return;
      if (address == null) {
        await _stopAirPlay('请连接有 IPv4 地址的 Wi-Fi 后重试');
        return;
      }
      _activeShowService = showService;
      final stream =
          await _startNativeStream(showService, localAddress: address);
      if (generation != _sessionGeneration) return;
      _monitorAirPlay(stream, generation);
      _airPlayPlayerGeneration = generation;
      _airPlay.setMethodCallHandler(
          (call) => _onAirPlayState(call, stream.port));
      final accepted = await _airPlay.invokeMethod<bool>('start', {
        'url': stream.toString(),
        'generation': generation,
        'hostHandle': showService.nativeHandleAddress,
      }).timeout(const Duration(seconds: 5));
      if (generation != _sessionGeneration) return;
      if (accepted != true) {
        _airPlayPlayerGeneration = null;
        await _stopAirPlay('无法启动 AirPlay');
      } else if (!isCasting) {
        _state = CastState.searching;
        notifyListeners();
      }
    } catch (error) {
      if (generation != _sessionGeneration) return;
      if (error is MissingPluginException) _airPlayPlayerGeneration = null;
      await _stopAirPlay(
          error is StateError ? error.message : '无法启动 AirPlay，请重试');
    }
  }

  Future<void> _onAirPlayState(MethodCall call, int port) async {
    final event = call.arguments;
    if (call.method != 'state' ||
        event is! Map ||
        event['generation'] != _sessionGeneration ||
        _airPlayPlayerGeneration != _sessionGeneration) {
      return;
    }
    switch (event['state']) {
      case 'playing':
        if (!_airPlayPortActive(port)) {
          await _stopAirPlay('投屏编码已停止');
          return;
        }
        _airPlayTimeout?.cancel();
        _state = CastState.casting;
        notifyListeners();
      case 'stopped':
        await _stopAirPlay();
      case 'failed':
        final error = event['error'];
        await _stopAirPlay(
            error is String && error.isNotEmpty ? error : 'AirPlay 播放失败');
    }
  }

  bool _airPlayPortActive(int port) {
    try {
      return _activeShowService?.castStreamPort == port;
    } catch (_) {
      return false;
    }
  }

  void _monitorAirPlay(Uri stream, int generation) {
    _receiverMonitor = Timer(_receiverMonitorInterval, () async {
      final address = await _wifiAddress();
      if (generation != _sessionGeneration) return;
      if (address != stream.host) {
        await _stopAirPlay('Wi-Fi 连接已改变，请重新投屏');
      } else if (!_airPlayPortActive(stream.port)) {
        await _stopAirPlay('投屏编码已停止');
      } else {
        _monitorAirPlay(stream, generation);
      }
    });
  }

  Future<void> _stopAirPlay([String? message]) async {
    if (!_isEnabled) return;
    final pending = _airPlayStop;
    if (pending != null) return pending;
    final generation = ++_sessionGeneration;
    _airPlayTimeout?.cancel();
    _cancelReceiverMonitor();
    _airPlay.setMethodCallHandler(null);
    _airPlayStop = _releaseAirPlay();
    await _airPlayStop;
    if (generation != _sessionGeneration) return;
    _airPlayStop = null;
    if (_activeShowService != null || _airPlayPlayerGeneration != null) {
      _state = CastState.idle;
      _lastError = '无法确认投屏已停止，请再次关闭 AirPlay';
      notifyListeners();
      return;
    }
    _isEnabled = false;
    _clearSession(message);
  }

  Future<void> _releaseAirPlay() async {
    final generation = _airPlayPlayerGeneration;
    if (generation != null) {
      try {
        await _airPlay.invokeMethod<void>('stop', {
          'generation': generation,
        }).timeout(const Duration(seconds: 3));
        _airPlayPlayerGeneration = null;
      } catch (error) {
        debugPrint('停止 AirPlay 失败：$error');
      }
    }
    try {
      _stopNativeStream(_activeShowService);
      if (_activeShowService?.castStreamPort == 0) _activeShowService = null;
    } catch (error) {
      debugPrint('停止投屏编码失败：$error');
    }
  }

  Future<void> enableCastMode() async {
    if (Platform.isIOS) return;
    if (!_isEnabled) {
      _isEnabled = true;
      _lastError = null;
      _devices = DlnaDiscoveryService.deduplicateDevices(_manualDevices);
      notifyListeners();
    }
    await refreshDevices();
  }

  Future<void> disableCastMode({
    KirakaraShowService? showService,
  }) async {
    if (Platform.isIOS) return _stopAirPlay();
    _isEnabled = false;
    _cancelDiscovery();
    final generation = _discoveryGeneration;
    await stopCast(showService: showService);
    if (generation != _discoveryGeneration || _isEnabled) return;
    _devices = const [];
    notifyListeners();
  }

  Future<void> refreshDevices() async {
    if (Platform.isIOS) return;
    if (!_isEnabled || _isDiscovering) return;
    final trace = diagnostics?.begin('search');
    _discoveryTrace = trace;
    final session = _sessionGeneration;
    final generation = ++_discoveryGeneration;
    _isDiscovering = true;
    _lastError = null;
    notifyListeners();
    final ssdpDevices = <DlnaDevice>[];
    final errors = <Object>[];

    void publishDevices() {
      if (!_isEnabled || generation != _discoveryGeneration) return;
      _devices = DlnaDiscoveryService.deduplicateDevices([
        ...ssdpDevices,
        ..._manualDevices,
      ]);
      notifyListeners();
    }

    void addDevice(DlnaDevice device) {
      final merged = DlnaDiscoveryService.deduplicateDevices([
        ...ssdpDevices,
        device,
      ]);
      ssdpDevices
        ..clear()
        ..addAll(merged);
      publishDevices();
    }

    void removeDevice(String usn) {
      final canonical = _canonicalUsn(usn);
      if (canonical.isEmpty) return;
      ssdpDevices.removeWhere((device) {
        final identity = device.udn.isNotEmpty ? device.udn : device.id;
        return _canonicalUsn(identity) == canonical;
      });
      publishDevices();
    }

    Future<void> discoverSsdp() async {
      try {
        final discovered = await _discoveryService.discover(
          onDevice: addDevice,
          onDeviceRemoved: removeDevice,
        );
        ssdpDevices
          ..clear()
          ..addAll(discovered);
      } catch (error, stack) {
        errors.add(error);
        if (generation == _discoveryGeneration &&
            session == _sessionGeneration) {
          trace?.fail(error, stack);
        }
      }
    }

    try {
      if (Platform.isAndroid) {
        await _multicast(true);
        if (!_isEnabled || generation != _discoveryGeneration) return;
      }
      await discoverSsdp();
      if (!_isEnabled || generation != _discoveryGeneration) return;
      _devices = DlnaDiscoveryService.deduplicateDevices([
        ...ssdpDevices,
        ..._manualDevices,
      ]);
      if (errors.isNotEmpty && session == _sessionGeneration) {
        _lastError = errors.map((error) => error.toString()).join('\n');
      }
    } catch (error, stack) {
      if (generation == _discoveryGeneration && session == _sessionGeneration) {
        trace?.fail(error, stack);
      }
      if (trace == null) rethrow;
    } finally {
      trace?.close();
      if (identical(_discoveryTrace, trace)) _discoveryTrace = null;
      if (_isEnabled && generation == _discoveryGeneration) {
        if (Platform.isAndroid) unawaited(_multicast(false));
        _isDiscovering = false;
        notifyListeners();
      }
    }
  }

  Future<DlnaDevice> addManualRenderer(String address) async {
    if (Platform.isIOS) throw UnsupportedError('请使用 AirPlay 选择设备');
    final trace = diagnostics?.begin('manual');
    _isEnabled = true;
    _lastError = null;
    notifyListeners();
    try {
      final device = await _discoveryService.resolveManualRenderer(address);
      _manualDevices = DlnaDiscoveryService.deduplicateDevices([
        ..._manualDevices,
        device,
      ]);
      _devices = DlnaDiscoveryService.deduplicateDevices([
        ..._devices,
        ..._manualDevices,
      ]);
      notifyListeners();
      return device;
    } catch (error, stack) {
      trace?.fail(error, stack);
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    } finally {
      trace?.close();
    }
  }

  Future<void> connectToDevice(
    DlnaDevice device,
    KirakaraShowService showService, {
    Future<void> Function()? closeStage,
  }) async {
    if (Platform.isIOS) return;
    if (_state == CastState.searching) return;
    final trace = diagnostics?.begin('connect');
    var generation = _sessionGeneration;
    var starting = false;
    try {
      if (closeStage != null) {
        trace?.step('stage');
        await closeStage();
        if (generation != _sessionGeneration) return;
      }
      final disconnect = _activeDevice?.id == device.id && isCasting;
      _isEnabled = true;
      trace?.step('stopOld');
      generation++;
      await _stopCast(showService, trace);
      if (generation != _sessionGeneration || disconnect) return;
      generation = ++_sessionGeneration;
      _connectingTrace = trace;
      _activeDevice = device;
      _targetName = device.friendlyName;
      _mpegTsUrl = null;
      _lastError = null;
      _state = CastState.searching;
      starting = true;
      notifyListeners();
      final startWatch = Stopwatch()..start();
      _activeShowService = showService;
      final streamUri = await _startNativeStream(
        showService,
        localAddress: device.localAddress,
        trace: trace,
      );
      if (generation != _sessionGeneration) return;
      debugPrint('[cast-timing] startCastStream '
          '${startWatch.elapsedMilliseconds}ms');
      _mpegTsUrl = streamUri.toString();

      startWatch.reset();
      Future<void> connect() => _controlPoint.setTransportUriAndPlay(
            device,
            streamUri,
            title: 'Kira Karaoke',
          );
      trace?.step('prepareRenderer');
      await (trace?.track(connect) ?? connect());
      debugPrint('[cast-timing] dlna setTransportUriAndPlay '
          '${startWatch.elapsedMilliseconds}ms');
      if (generation != _sessionGeneration) return;
      // The encoder can stop while we wait for the receiver's Play response.
      trace?.step('monitor');
      if ((trace != null || Platform.isMacOS) && showService.castStreamPort == 0) {
        trace?.step('encoderStopped');
        throw StateError('投屏输出已停止');
      }
      _state = CastState.casting;
      trace?.step('live');
      _connectingTrace = null;
      _liveTrace = trace;
      _startReceiverMonitor(device, generation);
      notifyListeners();
    } catch (error, stack) {
      if (generation != _sessionGeneration) return;
      trace?.fail(error, stack);
      if (!starting) rethrow;
      try {
        trace?.step('rollback');
        _stopNativeStream(showService);
      } catch (_) {
        // Keep the startup exception and its original stack.
      }
      _clearSession(error.toString());
      rethrow;
    } finally {
      if (identical(_connectingTrace, trace)) _connectingTrace = null;
      if (trace != _liveTrace) trace?.close();
    }
  }

  /// Keeps the existing raw stream test available for development tools.
  Future<void> startMpegTsDebugStream(
    KirakaraShowService showService,
  ) async {
    if (Platform.isIOS) return;
    _isEnabled = true;
    final stopped = _sessionGeneration + 1;
    await stopCast(showService: showService);
    if (stopped != _sessionGeneration) return;
    final generation = ++_sessionGeneration;
    _state = CastState.searching;
    _targetName = 'VLC 测试输出';
    _lastError = null;
    notifyListeners();
    try {
      final lanIp = await LanAddressResolver.detectIpv4();
      if (generation != _sessionGeneration) return;
      if (lanIp == null) {
        throw StateError('未找到可用的实体局域网 IPv4，请检查 Wi-Fi 或网线连接');
      }
      _activeShowService = showService;
      final streamUri = await _startNativeStream(
        showService,
        localAddress: lanIp,
      );
      if (generation != _sessionGeneration) return;
      _mpegTsUrl = streamUri.toString();
      _state = CastState.casting;
      notifyListeners();
    } catch (error) {
      if (generation != _sessionGeneration) return;
      _stopNativeStream(showService);
      _activeShowService = null;
      _targetName = null;
      _mpegTsUrl = null;
      _state = CastState.idle;
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> stopCast({KirakaraShowService? showService}) async {
    if (Platform.isIOS) return _stopAirPlay();
    final trace = diagnostics?.begin('stop');
    try {
      await _stopCast(showService, trace);
    } catch (error, stack) {
      trace?.fail(error, stack);
      rethrow;
    } finally {
      trace?.close();
    }
  }

  Future<void> _stopCast(
      KirakaraShowService? showService, CastOperation? trace) async {
    final generation = ++_sessionGeneration;
    _cancelReceiverMonitor();
    final stopWatch = Stopwatch()..start();
    final device = _activeDevice;
    final service = showService ?? _activeShowService;
    final releasing = Platform.isAndroid && service != null
        ? _stopAndroidStream(service)
        : null;
    if (device != null) {
      try {
        await _controlPoint.stop(device).timeout(const Duration(seconds: 3));
      } catch (_) {
        // The renderer may already be offline; local cleanup must still run.
      }
    }
    if (releasing != null) await releasing;
    if (generation != _sessionGeneration) return;
    if (!Platform.isAndroid) {
      try {
        if (trace != null) service?.setCastOperation(trace.nativeId);
        service?.stopCastStream();
      } catch (error) {
        // A failed stop must not strand a live session without a monitor,
        // or leave a cancelled connection permanently in "searching".
        var stillRunning = isCasting && _monitorNativePort;
        if (stillRunning) {
          try {
            stillRunning = service != null && service.castStreamPort != 0;
            if (stillRunning && _liveTrace != null) {
              service.setCastOperation(_liveTrace!.nativeId);
            }
          } catch (_) {
            // Preserve the stop error. The monitor will recheck the port.
          }
        }
        if (device != null && stillRunning) {
          _isEnabled = true;
          _startReceiverMonitor(device, generation);
          notifyListeners();
        } else {
          _clearSession(error.toString());
        }
        rethrow;
      }
    }
    debugPrint('[cast-timing] stopCast ${stopWatch.elapsedMilliseconds}ms');
    _clearSession();
  }

  void _clearSession([String? message]) {
    // A cancelled Play request can remain in flight after the stream stopped.
    _connectingTrace?.close();
    _connectingTrace = null;
    _liveTrace?.close();
    _liveTrace = null;
    _activeShowService = null;
    _activeDevice = null;
    _targetName = null;
    _mpegTsUrl = null;
    _lastError = message;
    _state = CastState.idle;
    notifyListeners();
  }

  Future<void> _stopAndroidStream(KirakaraShowService service) async {
    try {
      await service.changeAndroidCast(null);
    } catch (error) {
      debugPrint('Android cast stop failed: $error');
      service.stopCastStream();
    }
  }

  void _stopNativeStream(KirakaraShowService? service) {
    if (service == null) return;
    if (Platform.isAndroid) {
      unawaited(_stopAndroidStream(service));
    } else {
      service.stopCastStream();
    }
  }

  Future<Uri> _startNativeStream(
    KirakaraShowService showService, {
    required String localAddress,
    CastOperation? trace,
  }) async {
    trace?.step('ffi');
    if (trace != null) showService.setCastOperation(trace.nativeId);
    final started = Platform.isAndroid
        ? await showService.changeAndroidCast(0)
        : showService.startCastStream(0);
    trace?.step('returned');
    if (started) trace?.step('port');
    final port = started ? showService.castStreamPort : 0;
    if (!started || port == 0) {
      throw StateError('当前设备无法启动投屏编码或局域网输出服务');
    }
    if (Platform.isIOS) {
      return Uri.http('$localAddress:$port', '/cast/stage.m3u8');
    }
    return Uri.parse('http://$localAddress:$port/cast/stage.ts');
  }

  void _startReceiverMonitor(DlnaDevice device, int generation) {
    _cancelReceiverMonitor();
    _receiverSupportsPolling = true;
    _receiverPollFailures = 0;
    _receiverStoppedPolls = 0;
    _receiverMonitor = Timer.periodic(
      _receiverMonitorInterval,
      (_) => unawaited(_pollReceiver(device, generation)),
    );
  }

  Future<void> _pollReceiver(DlnaDevice device, int generation) async {
    if (generation != _sessionGeneration ||
        _state != CastState.casting ||
        _activeDevice?.id != device.id) {
      return;
    }
    if (_monitorNativePort) {
      final bool stopped;
      try {
        stopped = _activeShowService?.castStreamPort == 0;
      } catch (error, stack) {
        _finishRemoteDisconnect(generation, '无法读取投屏状态', 'monitor',
            cause: error, stack: stack);
        return;
      }
      if (stopped) {
        _finishRemoteDisconnect(
            generation, '投屏编码已停止，已恢复本机播放', 'encoderStopped');
        return;
      }
    }
    if (!_receiverSupportsPolling || _receiverPollInFlight) return;
    _receiverPollInFlight = true;
    try {
      final transportState = await _controlPoint.getTransportState(device);
      if (generation != _sessionGeneration || _activeDevice?.id != device.id) {
        return;
      }
      _receiverPollFailures = 0;
      if (transportState == DlnaTransportState.stopped ||
          transportState == DlnaTransportState.noMedia) {
        _receiverStoppedPolls++;
        if (_receiverStoppedPolls >= _receiverStoppedThreshold) {
          _finishRemoteDisconnect(generation, '投屏设备已断开连接', 'rendererStopped');
        }
      } else {
        _receiverStoppedPolls = 0;
      }
    } catch (error, stack) {
      if (generation != _sessionGeneration || _activeDevice?.id != device.id) {
        return;
      }
      if (error is! SocketException &&
          error is! TimeoutException &&
          error is! HttpException) {
        // Some older renderers can play a URI but reject GetTransportInfo.
        // Disable monitoring instead of tearing down a working stream.
        if (_monitorNativePort) {
          _receiverSupportsPolling = false;
        } else {
          _cancelReceiverMonitor();
        }
        debugPrint('DLNA receiver monitoring is unavailable: $error');
        return;
      }
      _receiverStoppedPolls = 0;
      _receiverPollFailures++;
      if (_receiverPollFailures >= _receiverFailureThreshold) {
        _finishRemoteDisconnect(generation, '无法连接投屏设备，投屏已断开', 'rendererOffline',
            cause: error, stack: stack);
      }
    } finally {
      _receiverPollInFlight = false;
    }
  }

  bool get _monitorNativePort =>
      Platform.isAndroid || Platform.isWindows || Platform.isMacOS || _liveTrace != null;

  void _finishRemoteDisconnect(int generation, String message, String reason,
      {Object? cause, StackTrace? stack}) {
    if (generation != _sessionGeneration) return;
    _sessionGeneration++;
    _cancelReceiverMonitor();
    _liveTrace?.step(reason);
    _liveTrace?.fail(cause ?? StateError(message), stack ?? StackTrace.current);
    try {
      _stopNativeStream(_activeShowService);
    } catch (_, cleanupStack) {
      debugPrintStack(stackTrace: cleanupStack);
    } finally {
      _clearSession(message);
    }
  }

  void _cancelReceiverMonitor() {
    _receiverMonitor?.cancel();
    _receiverMonitor = null;
    _receiverPollFailures = 0;
    _receiverStoppedPolls = 0;
  }

  static String _canonicalUsn(String value) =>
      value.trim().split('::').first.toLowerCase();

  @override
  void dispose() {
    if (Platform.isIOS) unawaited(_stopAirPlay());
    _cancelDiscovery();
    _sessionGeneration++;
    _cancelReceiverMonitor();
    try {
      _stopNativeStream(_activeShowService);
    } catch (_, stack) {
      debugPrintStack(stackTrace: stack);
    } finally {
      diagnostics?.close();
    }
    _activeShowService = null;
    super.dispose();
  }
}
