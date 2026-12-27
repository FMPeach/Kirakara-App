import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:kirakara_app/services/cast_diagnostics.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('kirakara-cast-'));
  tearDown(() => dir.deleteSync(recursive:true));

  test('only an exited writer is consumed, once; torn and private data are ignored', () async {
    final journal = CastDiagnostics(directory:dir);
    final live = journal.begin('connect');
    addTearDown(live.close);
    final sdk = Platform.environment['FLUTTER_ROOT']!;
    final child = await Process.run('$sdk/bin/cache/dart-sdk/bin/dart.exe',
        ['test/fixtures/cast_interrupted.dart', dir.path]);
    expect(child.exitCode,23,reason:child.stderr.toString());
    final report = journal.recover()!;
    expect(report.title,'上次投屏操作未正常结束');
    expect(report.details,contains('H.264 激活编码器'));
    expect(report.details,contains('NV12 初始化'));
    expect(report.details,contains('8086:1234'));
    expect(report.details,contains('0x80004005'));
    expect(report.details,contains('0x00002740'));
    expect(report.details,isNot(contains('192.168')));
    expect(journal.recover(),isNull);
    expect(dir.listSync().single.path,endsWith('${live.key}.app'));
    live.close();
    expect(dir.listSync(),isEmpty);
  },skip:!Platform.isWindows);

  test('normal completion, malformed journal, missing DLL and inaccessible directory', () {
    final journal = CastDiagnostics(directory:dir);
    journal.begin('search').close();
    final invalid = File('${dir.path}/0000000000000001.app')..writeAsStringSync('broken\n');
    expect(journal.recover(),isNull);
    invalid.writeAsStringSync('not a directory');
    final blocked = CastDiagnostics(directory: Directory(invalid.path));
    final reports = <CastReport>[];
    blocked.onReport = reports.add;
    final trace = blocked.begin('connect')..step('ffi');
    trace.fail(StateError('http://192.168.1.2/private'),StackTrace.current);
    trace.close();
    expect(reports.single.details,contains('调用 Show'));
    expect(reports.single.details,isNot(contains('private')));
  });
}
