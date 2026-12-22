import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'cast_service.dart';
import 'kirakara_show_service.dart';
import 'lan_server.dart';
import 'playback_service.dart';

/// Local playback follows the controller; Cast follows the receiver session.
class AndroidPlaybackPolicy with WidgetsBindingObserver {
  AndroidPlaybackPolicy(this.playback, this.show, this.lan, this.cast) {
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_event);
    show.authorizePlayback = _authorize;
    playback.addListener(_playbackChanged);
    cast.addListener(_castChanged);
    _castChanged();
  }

  final PlaybackService playback;
  final KirakaraShowService show;
  final LanServer lan;
  final CastService cast;
  final pictureInPicture = ValueNotifier(false);
  bool get _notControlling => _background || pictureInPicture.value;
  bool _closingPicture = false;
  String? _windowMode;
  static const _channel = MethodChannel('kirakara/android_session');
  bool _granted = false,
      _pending = false,
      _background = false,
      _disposed = false;
  String? _resumeItem;
  bool _interrupted = false;
  CastState _castState = CastState.idle;

  bool get _canPlay => cast.isCasting || (!_interrupted && !_notControlling);

  void _castChanged() {
    final next = cast.state;
    if (_castState == next) return;
    final previous = _castState;
    _castState = next;
    // Start on receiver selection while the activity is visible. Merely
    // opening the device list (SSDP discovery) leaves CastState idle.
    if (next == CastState.idle || previous == CastState.idle) {
      _windowMode = null;
      unawaited(_sendSession('castSession', next != CastState.idle));
    }
    if (next == CastState.casting) {
      // The receiver owns the sound. Leave other apps free to use the phone.
      _interrupted = false;
      _releaseFocus();
      _resume();
    } else if (previous == CastState.casting) {
      if (_notControlling) {
        _pauseLocalPlayback();
      } else if (playback.state.isPlaying) {
        // Show restores local output when the receiver disconnects.
        _authorize(() {});
      }
    }
    _syncWindow();
  }

  void _playbackChanged() {
    _releaseIfIdle();
    _syncWindow();
  }

  void _syncWindow() {
    if (_disposed || _closingPicture || !cast.isCasting) return;
    final state = playback.state;
    // The card reads song details in Flutter. Only the Android buttons need IPC.
    final mode = state.currentItem == null
        ? 'idle'
        : state.isPlaying
            ? 'playing'
            : 'paused';
    if (_windowMode == mode) return;
    _windowMode = mode;
    unawaited(_sendSession('castWindow', mode));
  }

  Future<void> _sendSession(String method, Object value) async {
    try {
      await _channel.invokeMethod<void>(method, value);
    } on PlatformException catch (error) {
      debugPrint('Android Cast session unavailable: ${error.code}');
    } on MissingPluginException {
      // The activity may already have released the session.
    }
  }

  bool _authorize(VoidCallback retry) {
    if (_closingPicture) return false;
    if (cast.isCasting || (_canPlay && _granted)) return true;
    if (_pending) return false;
    _pending = true;
    unawaited(_request(retry));
    return false;
  }

  Future<void> _request(VoidCallback retry) async {
    // Never dispatch a nested playback notification from a playback listener.
    await Future<void>.value();
    var ok = false;
    try {
      if (!_disposed && !cast.isCasting && _canPlay) {
        ok = await _channel.invokeMethod<bool>('request') == true;
      }
    } on PlatformException {
      ok = false;
    } finally {
      _pending = false;
    }
    if (_disposed) return;
    _granted = ok;
    // Connection may have completed while Android was deciding on focus.
    if (cast.isCasting) _releaseFocus();
    if (playback.state.currentItem == null || !playback.state.isPlaying) {
      _releaseIfIdle();
    } else if ((ok || cast.isCasting) && _canPlay) {
      retry();
    } else {
      playback.pause();
    }
  }

  void _releaseIfIdle() {
    if (playback.state.isPlaying && playback.state.currentItem != null) return;
    if (_interrupted && _resumeItem == playback.state.currentItem?.id) return;
    _releaseFocus();
  }

  void _releaseFocus() {
    if (_granted) {
      _granted = false;
      unawaited(_channel.invokeMethod<void>('release'));
    }
  }

  void _pause({required bool resume}) {
    final state = playback.state;
    if (!resume) _resumeItem = null;
    if (state.isPlaying) {
      if (resume) _resumeItem = state.currentItem?.id;
      playback.pause();
    }
    _releaseIfIdle();
  }

  void _pauseLocalPlayback() {
    _interrupted = false;
    _pause(resume: true);
  }

  void _resume() {
    if (!_canPlay) return;
    final item = _resumeItem;
    _resumeItem = null;
    if (item != null && item == playback.state.currentItem?.id) playback.play();
  }

  Future<void> _event(MethodCall call) async {
    if (_disposed) return;
    if (call.method == 'pictureInPicture') {
      pictureInPicture.value = call.arguments == true;
      return;
    }
    if (call.method == 'pictureClosed') {
      // The system can report the window gone before confirming dismissal.
      if (!cast.isCasting || _closingPicture) return;
      _closingPicture = true;
      try {
        _interrupted = false;
        _pause(resume: false);
        show.setFramePolling(false);
        await cast.disableCastMode(showService: show);
      } finally {
        _closingPicture = false;
      }
      return;
    }
    if (call.method == 'pictureControl') {
      if (!pictureInPicture.value ||
          !cast.isCasting ||
          _closingPicture ||
          playback.state.currentItem == null) {
        return;
      }
      switch (call.arguments) {
        case 'play':
          playback.play();
        case 'pause':
          playback.pause();
        case 'replay':
          playback.replay();
        case 'next':
          playback.next(requestedByUser: true);
      }
      return;
    }
    // Queued focus/noisy callbacks from the old local route can arrive late.
    if (cast.isCasting && call.method != 'network') return;
    switch (call.method) {
      case 'network':
        await _refreshLan();
      case 'loss':
        _interrupted = false;
        _pause(resume: false);
      case 'transient':
        _interrupted = true;
        _pause(resume: true);
      case 'gain':
        _interrupted = false;
        _resume();
    }
  }

  Future<void> _refreshLan() async {
    final before = lan.localUri;
    await lan.refreshAddress();
    if (!_disposed && before != lan.localUri && cast.isEnabled) {
      if (_notControlling) _pauseLocalPlayback();
      await cast.disableCastMode(showService: show);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _background = false;
      show.setFramePolling(true);
      unawaited(_refreshLan());
      _resume();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_background) return;
      _background = true;
      if (!cast.isCasting) _pauseLocalPlayback();
    }
  }

  void dispose() {
    _disposed = true;
    pictureInPicture.dispose();
    WidgetsBinding.instance.removeObserver(this);
    cast.removeListener(_castChanged);
    if (_castState != CastState.idle) {
      unawaited(_sendSession('castSession', false));
    }
    playback.removeListener(_playbackChanged);
    show.authorizePlayback = null;
    _channel.setMethodCallHandler(null);
    if (_granted || _pending) unawaited(_channel.invokeMethod<void>('release'));
  }
}
