import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import '../../domain/phone_order_qr_image.dart';
import '../../services/phone_order_qr_service.dart';
import '../../services/settings_service.dart';
import '../../services/preview_time_notifier.dart';

/// Positioned inside the controller's existing design canvas and Stage Stack.
/// Only the small cards are paint boundaries; the transparent hole stays live.
class PreviewInfoOverlay extends StatelessWidget {
  const PreviewInfoOverlay({
    super.key,
    required this.settingsService,
    required this.qrImages,
    required this.onQrTap,
    required this.time,
    this.showTime = true,
  });

  static const cardWidth = 180.0;
  static const _background = Color(0xf012151c);
  static const _border = Color(0x28ffffff);
  static const _foreground = Color(0xfff2efe9);

  final SettingsService settingsService;
  final PhoneOrderQrService qrImages;
  final VoidCallback onQrTap;
  final ValueListenable<PreviewTimeValue> time;
  final bool showTime;

  @override
  Widget build(BuildContext context) => Positioned(
        top: 24,
        right: 24,
        width: cardWidth,
        child: ListenableBuilder(
          listenable: settingsService,
          builder: (context, _) {
            final options = settingsService.previewOverlay;
            final displayTime = showTime && options.timeEnabled;
            final displayQr = options.qrEnabled;
            if (!displayTime && !displayQr) {
              return const SizedBox.shrink();
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (displayTime)
                  RepaintBoundary(
                    key: const ValueKey('preview-time-boundary'),
                    child: _PreviewTimeCard(time: time),
                  ),
                if (displayQr)
                  _PreviewQrSlot(
                    key: const ValueKey('preview-qr-slot'),
                    qrImages: qrImages,
                    onTap: onQrTap,
                    gap: displayTime,
                  ),
              ],
            );
          },
        ),
      );
}

class _PreviewTimeCard extends StatelessWidget {
  const _PreviewTimeCard({required this.time});

  final ValueListenable<PreviewTimeValue> time;

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('preview-time-card'),
        height: 45,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: PreviewInfoOverlay._background,
          border: Border.all(color: PreviewInfoOverlay._border),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.schedule_outlined,
                size: 18, color: Color(0xff94a3b8)),
            const SizedBox(width: 8),
            Flexible(
              child: ValueListenableBuilder<PreviewTimeValue>(
                valueListenable: time,
                builder: (context, value, _) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    value.label,
                    maxLines: 1,
                    style: const TextStyle(
                      color: PreviewInfoOverlay._foreground,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      height: 1.25,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}

class _PreviewQrSlot extends StatelessWidget {
  const _PreviewQrSlot({
    super.key,
    required this.qrImages,
    required this.onTap,
    required this.gap,
  });

  final PhoneOrderQrService qrImages;
  final VoidCallback onTap;
  final bool gap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: qrImages,
        builder: (context, _) {
          final image = qrImages.image;
          if (image == null) return const SizedBox.shrink();
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (gap) const SizedBox(height: 10),
              RepaintBoundary(
                child: _PreviewQrCard(image: image, onTap: onTap),
              ),
            ],
          );
        },
      );
}

class _PreviewQrCard extends StatelessWidget {
  const _PreviewQrCard({required this.image, required this.onTap});

  final PhoneOrderQrImage image;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '扫码点歌',
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            key: const ValueKey('preview-qr-card'),
            width: PreviewInfoOverlay.cardWidth,
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 15),
            decoration: BoxDecoration(
              color: PreviewInfoOverlay._background,
              border: Border.all(color: PreviewInfoOverlay._border),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.memory(
                    image.pngBytes,
                    width: 150,
                    height: 150,
                    filterQuality: FilterQuality.none,
                    excludeFromSemantics: true,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  '扫码点歌',
                  style: TextStyle(
                    color: PreviewInfoOverlay._foreground,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
