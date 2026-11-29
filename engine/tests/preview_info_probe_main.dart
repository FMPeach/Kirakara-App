// Run with flutterw run -d windows -t engine/tests/preview_info_probe_main.dart
// and --dart-define=KIRAKARA_PREVIEW_FIXTURE_ROOT=<local fixture directory>.
// Uses the normal binding: LiveTestWidgetsFlutterBinding schedules extra frames.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kirakara_app/domain/media_asset.dart';
import 'package:kirakara_app/domain/preview_overlay_options.dart';
import 'package:kirakara_app/domain/song.dart';
import 'package:kirakara_app/engine/kirakara_stage_renderer.dart';
import 'package:kirakara_app/services/kirakara_show_service.dart';
import 'package:kirakara_app/services/native_window_service.dart';
import 'package:kirakara_app/services/phone_order_qr_service.dart';
import 'package:kirakara_app/services/playback_service.dart';
import 'package:kirakara_app/services/queue_service.dart';
import 'package:kirakara_app/services/settings_service.dart';
import 'package:kirakara_app/services/stage_texture_service.dart';
import 'package:kirakara_app/ui/stage/preview_info_overlay.dart';
import 'package:kirakara_app/ui/stage/stage_preview_host.dart';
import 'package:kirakara_app/ui/widgets/kira_design_canvas.dart';

const _root = String.fromEnvironment('KIRAKARA_PREVIEW_FIXTURE_ROOT');
const _compositor = MethodChannel('kirakara/dcomp_compositor');

void _check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

Future<Map<String, Object?>> _diagnostics() async =>
    (await _compositor.invokeMapMethod<String, Object?>('getDiagnostics'))!;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _check(_root.isNotEmpty, 'Set KIRAKARA_PREVIEW_FIXTURE_ROOT.');
  final directory = Directory.systemTemp.createTempSync('preview_native_');
  final queue = QueueService();
  final playback = PlaybackService(queueService: queue)..setVolume(0);
  final show = KirakaraShowService(playbackService: playback);
  final texture = StageTextureController();
  final renderer =
      KirakaraStageRenderer(showService: show, stageTextureController: texture);
  final settings = SettingsService(
      initialCacheDirectoryPath: directory.path,
      settingsFilePath: '${directory.path}/settings.json');
  final qr = PhoneOrderQrService();
  final navigator = GlobalKey<NavigatorState>();
  final report = <String, Object?>{'passed': false};
  try {
    show.start();
    _check(show.nativeHandleAddress != 0, 'Show DLL did not start.');
    await qr.updateEndpoint(Uri.parse('http://127.0.0.1:7391'));
    final originalImage = qr.image;
    _check(originalImage != null, 'Shared QR generation failed.');
    runApp(MaterialApp(
      navigatorKey: navigator,
      home: Scaffold(
        backgroundColor: const Color(0xff17181c),
        body: KiraDesignCanvas(
          child: Stack(children: [
            Positioned(
              left: 30,
              top: 120,
              width: 1220,
              height: 686.25,
              child: StagePreviewHost(
                playbackService: playback,
                stageRenderer: renderer,
                overlays: [
                  PreviewInfoOverlay(
                    settingsService: settings,
                    qrImages: qr,
                    time: show.previewTime,
                    onQrTap: () {},
                  ),
                ],
              ),
            ),
          ]),
        ),
      ),
    ));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _check(texture.isComposed, 'Expected the existing composed Stage backend.');

    MediaAsset asset(MediaAssetType type, String file) {
      final path = '$_root${Platform.pathSeparator}$file';
      _check(File(path).existsSync(), 'Missing fixture: $path');
      return MediaAsset(id: file, type: type, uri: Uri.file(path));
    }

    playback.setCurrentSong(
        Song(
          id: 'preview-regression-fixture',
          title: 'Preview regression',
          category: 'test',
          assets: [
            asset(MediaAssetType.video, 'video.mp4'),
            asset(MediaAssetType.lyric, 'krl.krl'),
            asset(MediaAssetType.vocal, 'vocal.m4a'),
            asset(MediaAssetType.accompaniment, 'inst.m4a'),
          ],
        ),
        startPlaying: true);
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    while (show.enginePosition < const Duration(seconds: 1) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    _check(show.enginePosition >= const Duration(seconds: 1),
        'Local fixture did not start playing.');

    final samples = <Map<String, Object?>>[];
    report['samples'] = samples;
    Future<void> sampleMode(String mode) async {
      for (final qrEnabled in [false, true]) {
        for (final timeEnabled in [false, true]) {
          await settings.setPreviewOverlay(PreviewOverlayOptions(
              timeEnabled: timeEnabled, qrEnabled: qrEnabled));
          await Future<void>.delayed(const Duration(milliseconds: 400));
          final before = await _diagnostics();
          final positionBefore = show.previewTime.value.elapsedSeconds;
          final watch = Stopwatch()..start();
          await Future<void>.delayed(const Duration(milliseconds: 2500));
          final after = await _diagnostics();
          watch.stop();
          int delta(String key) => (after[key]! as int) - (before[key]! as int);
          final sample = <String, Object?>{
            'mode': mode,
            'qr': qrEnabled,
            'time': timeEnabled,
            'elapsedMs': watch.elapsedMilliseconds,
            'positionBefore': positionBefore,
            'positionAfter': show.previewTime.value.elapsedSeconds,
            'flutterPresents': delta('flutterPresentCount'),
            'stagePresents': delta('stagePresentCount'),
            'detaches': delta('stageDetachCount'),
            'geometryUpdates': delta('stageGeometryUpdateCount'),
            'resourceGenerations': delta('stageResourceGeneration'),
            'rssBytes': ProcessInfo.currentRss,
          };
          samples.add(sample);
          debugPrint('[preview-info-sample] ${jsonEncode(sample)}');
          for (final counter in [
            'stageDetachCount',
            'stageGeometryUpdateCount',
            'stageResourceGeneration',
            'stageDeviceRemovedCount',
          ]) {
            _check(delta(counter) == 0, '$mode: unexpected $counter');
          }
          _check(delta('stagePresentCount') > 15,
              '$mode: Stage is not presenting.');
          _check(show.previewTime.value.elapsedSeconds > positionBefore,
              '$mode: sampled time stopped advancing.');
          _check(delta('flutterPresentCount') <= (timeEnabled ? 6 : 2),
              '$mode: unexpected Flutter frame pump.');
          _check(!timeEnabled || delta('flutterPresentCount') >= 1,
              '$mode: visible time did not present.');
          _check(
              identical(qr.image, originalImage), 'QR image was regenerated.');
        }
      }
    }

    await sampleMode('single');
    final displays = await const NativeWindowService().getDisplays();
    final secondary =
        displays.where((display) => display['isPrimary'] == false);
    report['dualScreenAvailable'] = secondary.isNotEmpty;
    if (secondary.isNotEmpty) {
      final display = secondary.first;
      show.setStageWindowRect(
        x: (display['left']! as num).toInt(),
        y: (display['top']! as num).toInt(),
        width: (display['width']! as num).toInt(),
        height: (display['height']! as num).toInt(),
      );
      show.setStageWindowVisible(true);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      await sampleMode('dual');
      show.setStageWindowVisible(false);
    }

    final beforeDialog = await _diagnostics();
    for (var i = 0; i < 3; i++) {
      final closed = showDialog<void>(
        context: navigator.currentContext!,
        barrierColor: Colors.black54,
        builder: (context) => const AlertDialog(title: Text('预览回归')),
      );
      await Future<void>.delayed(const Duration(milliseconds: 350));
      navigator.currentState!.pop();
      await closed;
      await renderer.invalidatePreviewComposition();
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    final afterDialog = await _diagnostics();
    _check(afterDialog['stageDetachCount'] == beforeDialog['stageDetachCount'],
        'Modal transitions detached Stage.');
    _check(
        afterDialog['stageResourceGeneration'] ==
            beforeDialog['stageResourceGeneration'],
        'Modal transitions replaced Stage resources.');
    report['beforeDialog'] = beforeDialog;
    report['afterDialog'] = afterDialog;
    playback.pause();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final paused = show.previewTime.value;
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    _check(
        show.previewTime.value.itemId == paused.itemId &&
            show.previewTime.value.elapsedSeconds == paused.elapsedSeconds,
        'Paused time kept advancing.');
    playback.replay();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    _check(
        show.previewTime.value.itemId != null &&
            show.previewTime.value.elapsedSeconds <= 1,
        'Replay did not reset the displayed time.');
    playback.next(requestedByUser: true);
    _check(show.previewTime.value.label == '未播放歌曲',
        'Stopping the last song did not restore the idle label.');
    report['pauseReplayAndIdlePassed'] = true;
    report['passed'] = true;
  } catch (error, stack) {
    report['error'] = error.toString();
    debugPrintStack(stackTrace: stack);
  } finally {
    debugPrint('[preview-info] ${jsonEncode(report)}');
    final reportPath = Platform.environment['KIRAKARA_PREVIEW_REPORT'];
    if (reportPath != null) {
      File(reportPath).parent.createSync(recursive: true);
      File(reportPath).writeAsStringSync(jsonEncode(report));
    }
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    show.setStageWindowVisible(false);
    await texture.setActive(false);
    await texture.detach();
    await show.dispose();
    playback.dispose();
    queue.dispose();
    settings.dispose();
    qr.dispose();
    directory.deleteSync(recursive: true);
    exit(report['passed'] == true ? 0 : 1);
  }
}
