import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/services/cast_diagnostics.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('kirakara-cast-'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('only exited writers are consumed once, ignoring torn and private data',
      () async {
    final journal = CastDiagnostics(directory: dir);
    final live = journal.begin('connect');
    addTearDown(live.close);
    final sdk = Platform.environment['FLUTTER_ROOT'] ?? '.kfe/sdk';
    final child = await Process.run('$sdk/bin/cache/dart-sdk/bin/dart.exe',
        ['test/fixtures/cast_interrupted.dart', dir.path]);
    expect(child.exitCode, 23, reason: child.stderr.toString());
    final report = journal.recover()!;
    expect(report.title, '上次投屏操作未正常结束');
    expect(report.details, contains('H.264 激活编码器'));
    expect(report.details, contains('NV12 初始化'));
    expect(report.details, contains('8086:1234'));
    expect(report.details, contains('0x80004005'));
    expect(report.details, contains('0x00002740'));
    expect(report.details, isNot(contains('192.168')));
    expect(journal.recover(), isNull);
    expect(dir.listSync().single.path, endsWith('${live.key}.app'));
    live.close();
    expect(dir.listSync(), isEmpty);
  }, skip: !Platform.isWindows);

  test('fallback preserves precise first and last failures across rollback', () {
    final reports = <CastReport>[];
    final journal = CastDiagnostics(directory: dir)..onReport = reports.add;
    final trace = journal.begin('connect')..step('returned');
    File('${dir.path}/${trace.key}.show').writeAsStringSync(
      'host|start|enter|\n'
      'worker|profile|info|1920x1080@60 direct\n'
      'h264|mft|info|Hardware MFT\n'
      'h264|activate|hr|0x80004005\n'
      'h264|thread|hr|0x80004005\n'
      'worker|video|fail|\n'
      'worker|profile|info|1920x1080@30 software\n'
      'h264|mft|info|Software MFT\n'
      'http|listen|enter|\n'
      'http|bind|wsa|0x00002740\n'
      'host|rollback|ok|\n'
      'host|start|fail|\n',
    );
    trace.fail(StateError('not for display'), StackTrace.current);
    trace.close();
    final details = reports.single.details;
    expect(details, contains('H.264 激活编码器 · HRESULT 0x80004005'));
    expect(details, contains('HTTP bind · Winsock 0x00002740'));
    expect(details, contains('1920x1080@60 硬编直通'));
    expect(details, contains('1920x1080@30 软编'));
    expect(details, contains('Software MFT'));
    expect(details, isNot(contains('Hardware MFT')));
    expect(details, isNot(contains('尚未返回')));
    expect(dir.listSync(), isEmpty);
  });

  test('a new profile drops a stale wait from a rejected encoder', () {
    final reports = <CastReport>[];
    final journal = CastDiagnostics(directory: dir)..onReport = reports.add;
    final trace = journal.begin('connect')..step('ffi');
    File('${dir.path}/${trace.key}.show').writeAsStringSync(
      'worker|profile|info|1920x1080@60 direct\n'
      'h264|output|enter|\n'
      'worker|profile|info|1920x1080@60 readback\n'
      'h264|configure|enter|\n'
      'h264|configure|ok',
    );
    trace.fail(StateError('private'), StackTrace.current);
    trace.close();
    expect(reports.single.details, contains('尚未返回　H.264 配置编码器'));
    expect(reports.single.details, isNot(contains('首个编码输出')));
    expect(reports.single.details, contains('硬编回读'));
  });

  test('normal completion, malformed journal and inaccessible directory', () {
    final journal = CastDiagnostics(directory: dir);
    journal.begin('search').close();
    final invalid = File('${dir.path}/0000000000000001.app')
      ..writeAsStringSync('broken\n');
    expect(journal.recover(), isNull);
    invalid.writeAsStringSync('not a directory');
    final blocked = CastDiagnostics(directory: Directory(invalid.path));
    final reports = <CastReport>[];
    blocked.onReport = reports.add;
    final trace = blocked.begin('connect')..step('ffi');
    expect(trace.nativeId, 0);
    trace.fail(StateError('http://192.168.1.2/private'), StackTrace.current);
    trace.close();
    expect(reports.single.details, contains('调用 Show'));
    expect(reports.single.details, isNot(contains('private')));
  });
}
