import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'cast_service.dart';
import 'kirakara_show_service.dart';
import 'lan_server.dart';
import 'playback_service.dart';

/// The program, including requests from LAN clients, stays foreground-only.
class AndroidPlaybackPolicy with WidgetsBindingObserver {
  AndroidPlaybackPolicy(this.playback, this.show, this.lan, this.cast) {
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler(_event);
    show.authorizePlayback = _authorize;
    playback.addListener(_releaseIfIdle);
  }

  final PlaybackService playback;
  final KirakaraShowService show;
  final LanServer lan;
  final CastService cast;
  static const _channel = MethodChannel('kirakara/android_session');
  bool _granted = false,
      _pending = false,
      _background = false,
      _disposed = false;
  String? _resumeItem;
  bool _interrupted = false;

  bool _authorize(VoidCallback retry) {
    if (!_background && _granted && !_interrupted) return true;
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
      if (!_disposed && !_background && !_interrupted) {
        ok = await _channel.invokeMethod<bool>('request') == true;
      }
    } on PlatformException {
      ok = false;
    } finally {
      _pending = false;
    }
    if (_disposed) return;
    _granted = ok;
    if (playback.state.currentItem == null || !playback.state.isPlaying) {
      _releaseIfIdle();
    } else if (ok && !_background && !_interrupted) {
      retry();
    } else {
      playback.pause();
    }
  }

  void _releaseIfIdle() {
    if (playback.state.isPlaying && playback.state.currentItem != null) return;
    if (_interrupted && _resumeItem == playback.state.currentItem?.id) return;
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

  void _resume() {
    if (_background || _interrupted) return;
    final item = _resumeItem;
    _resumeItem = null;
    if (item != null && item == playback.state.currentItem?.id) playback.play();
  }

  Future<void> _event(MethodCall call) async {
    if (_disposed) return;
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
      await cast.disableCastMode(showService: show);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _background = false;
      unawaited(_refreshLan());
      _resume();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (_background) return;
      _background = true;
      _interrupted = false;
      _pause(resume: true);
      if (cast.isEnabled) unawaited(cast.disableCastMode(showService: show));
    }
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    playback.removeListener(_releaseIfIdle);
    show.authorizePlayback = null;
    _channel.setMethodCallHandler(null);
    if (_granted || _pending) unawaited(_channel.invokeMethod<void>('release'));
  }
}
