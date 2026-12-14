import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/domain/phone_order_qr_image.dart';
import 'package:kirakara_app/domain/preview_overlay_options.dart';
import 'package:kirakara_app/services/phone_order_qr_service.dart';
import 'package:kirakara_app/services/settings_service.dart';
import 'package:kirakara_app/services/preview_time_notifier.dart';
import 'package:kirakara_app/ui/stage/preview_info_overlay.dart';
import 'package:kirakara_app/ui/widgets/kira_design_canvas.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final endpoint = Uri.parse('http://192.168.1.2:7391');
  late PhoneOrderQrImage png;
  late SettingsService settings;
  late _CountingQrImages qrImages;
  late _CountingTime time;
  var renders = 0;
  var taps = 0;

  setUpAll(() async {
    png = await PhoneOrderQrService.renderImage(endpoint, 1);
  });

  setUp(() {
    final directory = Directory.systemTemp.createTempSync('preview_info_');
    settings = SettingsService(
      initialCacheDirectoryPath: directory.path,
      settingsFilePath: '${directory.path}/settings.json',
    );
    renders = 0;
    taps = 0;
    time = _CountingTime();
    qrImages = _CountingQrImages(renderer: (uri, revision) async {
      renders++;
      return PhoneOrderQrImage(
        endpoint: uri,
        revision: revision,
        pixelSize: png.pixelSize,
        modules: png.modules,
        pngBytes: png.pngBytes,
      );
    });
    addTearDown(() {
      settings.dispose();
      qrImages.dispose();
      time.dispose();
      directory.deleteSync(recursive: true);
    });
  });

  Widget host({bool casting = false}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 640,
              height: 360,
              child: Stack(
                children: [
                  if (casting) const Text('Cast'),
                  PreviewInfoOverlay(
                    settingsService: settings,
                    qrImages: qrImages,
                    onQrTap: () => taps++,
                    time: time,
                    showTime: !casting,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  testWidgets('uses the shared PNG and hides when no address is available',
      (tester) async {
    await tester.pumpWidget(host());
    expect(find.byKey(const ValueKey('preview-qr-card')), findsNothing);
    await qrImages.updateEndpoint(endpoint);
    await tester.pump();
    expect(find.text('扫码点歌'), findsOneWidget);
    final provider =
        tester.widget<Image>(find.byType(Image)).image as MemoryImage;
    expect(identical(provider.bytes, qrImages.image!.pngBytes), isTrue);
    await tester.tap(find.byKey(const ValueKey('preview-qr-card')));
    expect(taps, 1);
    for (var i = 0; i < 20; i++) {
      await qrImages.updateEndpoint(endpoint);
      await tester.pumpWidget(host());
    }
    expect(renders, 1);
    await qrImages.updateEndpoint(null);
    await tester.pump();
    expect(find.byKey(const ValueKey('preview-qr-card')), findsNothing);
  });

  testWidgets(
      'preview switch hides its card and releases the image subscription',
      (tester) async {
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(host());
    expect(qrImages.listeners, 1);
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(qrEnabled: false));
    await tester.pump();
    expect(find.byKey(const ValueKey('preview-qr-card')), findsNothing);
    expect(qrImages.listeners, 0);
  });

  testWidgets(
      'Cast hides time card and listener while keeping QR controlled by switch',
      (tester) async {
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(host());
    expect(qrImages.listeners, 1);
    final qrTopWithoutTime =
        tester.getTopLeft(find.byKey(const ValueKey('preview-qr-card'))).dy;
    final initialImageElement = tester.element(find.byType(Image));
    await tester.pumpWidget(host(casting: true));
    expect(
      identical(tester.element(find.byType(Image)), initialImageElement),
      isTrue,
    );
    for (final showTime in [false, true]) {
      for (final qr in [true, false]) {
        await settings.setPreviewOverlay(
            PreviewOverlayOptions(timeEnabled: showTime, qrEnabled: qr));
        await tester.pumpWidget(host(casting: true));
        expect(find.byKey(const ValueKey('preview-time-card')), findsNothing);
        expect(time.listeners, 0);
        if (qr) {
          expect(find.byKey(const ValueKey('preview-qr-card')), findsOneWidget);
          expect(qrImages.listeners, 1);
          expect(
            tester
                .getTopLeft(find.byKey(const ValueKey('preview-qr-card')))
                .dy,
            qrTopWithoutTime,
          );
        } else {
          expect(find.byKey(const ValueKey('preview-qr-card')), findsNothing);
          expect(qrImages.listeners, 0);
        }
        time.sample(
          itemId: 'cast-song',
          loaded: true,
          position: const Duration(seconds: 74),
          duration: const Duration(seconds: 314),
        );
        await tester.pump();
        expect(find.text('01:14/05:14'), findsNothing);
      }
    }
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    await tester.pumpWidget(host());
    expect(find.text('扫码点歌'), findsOneWidget);
    expect(find.text('01:14/05:14'), findsOneWidget);
    expect(renders, 1);
  });

  testWidgets('clock stays visible in idle, pause and sampled playback',
      (tester) async {
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    await tester.pumpWidget(host());
    expect(find.text('未播放歌曲'), findsOneWidget);
    expect(find.byIcon(Icons.schedule_outlined), findsOneWidget);
    time.sample(
        itemId: 'a',
        loaded: true,
        position: const Duration(seconds: 74),
        duration: const Duration(seconds: 314));
    await tester.pump();
    expect(find.text('01:14/05:14'), findsOneWidget);
    expect(find.byIcon(Icons.schedule_outlined), findsOneWidget);
    time.sample(
        itemId: 'a',
        loaded: true,
        position: const Duration(seconds: 74),
        duration: const Duration(seconds: 314));
    await tester.pump();
    expect(find.text('01:14/05:14'), findsOneWidget);
  });

  testWidgets('equal-width cards reflow without replacing the QR image',
      (tester) async {
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(host());
    final timeCard = find.byKey(const ValueKey('preview-time-card'));
    final qrCard = find.byKey(const ValueKey('preview-qr-card'));
    final top = tester.getTopLeft(timeCard).dy;
    expect(tester.getSize(timeCard).width, tester.getSize(qrCard).width);
    expect(
        tester.getTopLeft(qrCard).dy, tester.getBottomLeft(timeCard).dy + 10);
    final imageElement = tester.element(find.byType(Image));
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: false));
    await tester.pump();
    expect(timeCard, findsNothing);
    expect(time.listeners, 0);
    expect(tester.getTopLeft(qrCard).dy, top);
    expect(identical(tester.element(find.byType(Image)), imageElement), isTrue);
    await settings.setPreviewOverlay(
        const PreviewOverlayOptions(timeEnabled: true, qrEnabled: false));
    await tester.pump();
    expect(timeCard, findsOneWidget);
    expect(qrCard, findsNothing);
    await settings.setPreviewOverlay(
        const PreviewOverlayOptions(timeEnabled: false, qrEnabled: false));
    await tester.pump();
    expect(timeCard, findsNothing);
    expect(qrCard, findsNothing);
    expect(time.listeners, 0);
    expect(qrImages.listeners, 0);
  });

  testWidgets('time updates leave the QR widget and decoded image unchanged',
      (tester) async {
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(host());
    final image = tester.widget<Image>(find.byType(Image));
    final imageElement = tester.element(find.byType(Image));
    for (var seconds = 0; seconds < 20; seconds++) {
      time.sample(
          itemId: 'a',
          loaded: true,
          position: Duration(seconds: seconds),
          duration: const Duration(seconds: 314));
      await tester.pump();
      expect(
          identical(tester.widget<Image>(find.byType(Image)), image), isTrue);
      expect(
          identical(tester.element(find.byType(Image)), imageElement), isTrue);
    }
    expect(renders, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the information column inherits design-canvas scaling',
      (tester) async {
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1920, 1080);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: KiraDesignCanvas(
          child: Stack(children: [
        PreviewInfoOverlay(
            settingsService: settings,
            qrImages: qrImages,
            time: time,
            onQrTap: () {}),
      ])),
    )));
    final timeCard = find.byKey(const ValueKey('preview-time-card'));
    final qrCard = find.byKey(const ValueKey('preview-qr-card'));
    final original = tester.getRect(timeCard);
    final originalQr = tester.getRect(qrCard);
    tester.view.physicalSize = const Size(960, 540);
    await tester.pump();
    final scaled = tester.getRect(timeCard);
    expect(scaled.width, original.width / 2);
    expect(scaled.height, original.height / 2);
    expect(scaled.top, original.top / 2);
    expect(tester.getRect(qrCard).width, originalQr.width / 2);
    expect(tester.getRect(qrCard).top, originalQr.top / 2);
    expect(renders, 1);
    time.sample(
        itemId: 'long',
        loaded: true,
        position: const Duration(hours: 10),
        duration: const Duration(hours: 120));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getRect(timeCard), scaled);
  });

  testWidgets('default time card is hidden without a time subscription',
      (tester) async {
    await qrImages.updateEndpoint(endpoint);
    await tester.pumpWidget(host());
    expect(find.byKey(const ValueKey('preview-time-card')), findsNothing);
    expect(find.byKey(const ValueKey('preview-qr-card')), findsOneWidget);
    expect(time.listeners, 0);
    await settings
        .setPreviewOverlay(const PreviewOverlayOptions(timeEnabled: true));
    await tester.pump();
    expect(find.byKey(const ValueKey('preview-time-card')), findsOneWidget);
    expect(time.listeners, 1);
  });
}

class _CountingTime extends PreviewTimeNotifier {
  int listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners--;
    super.removeListener(listener);
  }
}

class _CountingQrImages extends PhoneOrderQrService {
  _CountingQrImages({super.renderer});

  int listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    listeners++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listeners--;
    super.removeListener(listener);
  }
}
