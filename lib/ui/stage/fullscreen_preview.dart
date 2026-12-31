import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/playback_state.dart';
import '../../services/playback_service.dart';
import '../../services/preview_time_notifier.dart';

part 'fullscreen_controls.dart';

class FullscreenPreview extends StatefulWidget {
  const FullscreenPreview({
    super.key,
    required this.playback,
    required this.time,
    required this.onExit,
    required this.onQueue,
    required this.onQr,
  });

  final PlaybackService playback;
  final ValueListenable<PreviewTimeValue> time;
  final VoidCallback onExit;
  final VoidCallback onQueue;
  final VoidCallback onQr;

  @override
  State<FullscreenPreview> createState() => _FullscreenPreviewState();
}

class _FullscreenPreviewState extends State<FullscreenPreview> {
  final _focus = FocusNode();
  Timer? _hideTimer;
  bool _visible = false;
  bool _covered = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final covered = ModalRoute.isCurrentOf(context) == false;
    if (covered == _covered) return;
    _covered = covered;
    _visible = !covered;
    _hideTimer?.cancel();
    if (!covered) {
      _focus.requestFocus();
      _restartTimer();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _restartTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), _hide);
  }

  void _show() {
    if (_covered) return;
    if (!_visible) setState(() => _visible = true);
    _restartTimer();
  }

  void _hide() {
    _hideTimer?.cancel();
    Tooltip.dismissAllToolTips();
    if (_focus.hasFocus) _focus.requestFocus();
    setState(() => _visible = false);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_covered || event is KeyUpEvent) return KeyEventResult.ignored;
    _show();
    if (event.logicalKey == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && widget.playback.state.currentItem != null) {
        widget.playback.togglePlayPause();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: MouseRegion(
        cursor: _visible || _covered
            ? SystemMouseCursors.basic
            : SystemMouseCursors.none,
        onHover: (_) => _show(),
        child: Listener(
          onPointerMove: (event) {
            if (event.kind == PointerDeviceKind.mouse) _show();
          },
          onPointerDown: (_) => _hideTimer?.cancel(),
          onPointerUp: (_) {
            if (_visible) _restartTimer();
          },
          onPointerCancel: (_) {
            if (_visible) _restartTimer();
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _visible ? _hide() : _show(),
                onDoubleTap: widget.onExit,
              ),
              IgnorePointer(
                ignoring: !_visible,
                child: ExcludeFocus(
                  excluding: !_visible,
                  child: SafeArea(
                    child: ListenableBuilder(
                      listenable: widget.playback,
                      builder: (context, _) => _Controls(
                        preview: widget,
                        visible: _visible,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
