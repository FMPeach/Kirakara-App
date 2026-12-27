import 'dart:io';
import '../../lib/services/cast_diagnostics.dart';

// Only the disposable child exits without closing its writer.
void main(List<String> args) {
  final directory = Directory(args.single);
  final journal = CastDiagnostics(directory:directory)..version='v0.2.8 Beta';
  final op = journal.begin('connect')..step('ffi');
  File('${directory.path}/${op.key}.show').writeAsStringSync(
      'worker|nv12|ok|\nh264|activate|enter|\n'
      'worker|gpu|info|http://192.168.0.1/token\n'
      'worker|ids|info|8086:1234\nworker|device|hr|0x80004005\n'
      'http|listen|wsa|0x00002740\nh264|activate|ok', flush:true);
  journal.begin('search');
  exit(23);
}
