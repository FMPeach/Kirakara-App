import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'media_range.dart';

/// The owner lends extra permits for one bounded window. No media crosses
/// the platform channel. Completion acknowledges that all helpers retired.
abstract interface class VideoRangeTransfer {
  /// Bytes used, zero on a transient miss, or [rangeRejected] when the
  /// server/representation cannot safely be used for further speculation.
  Future<int> accelerate(VideoRangePlan plan);
  void revoke();
}

const mediaMiB = 1024 * 1024;
const rangeRejected = -1;

/// Use the same byte geometry for the isolate and WinHTTP. Near EOF share
/// the remaining bytes, leaving the primary a head start over each helper.
class VideoRangePlan {
  const VideoRangePlan._(this.lanes, this.gap, this.length);

  final int lanes;
  final int gap;
  final int length;

  static const minBlock = mediaMiB ~/ 4;
  static const minGap = 2 * minBlock;

  static int maxHelpers(int remaining) =>
      ((remaining - minGap) ~/ minBlock).clamp(0, 3);

  static VideoRangePlan plan(int remaining, int lanes, {required bool probe}) {
    assert(
        lanes > 0 && lanes <= maxHelpers(remaining) && (!probe || lanes == 1));
    final gap = (probe ? 2 : 3) * mediaMiB;
    final length = (probe ? 1 : 2) * mediaMiB;
    if (remaining >= gap + lanes * length) {
      return VideoRangePlan._(lanes, gap, length);
    }
    // Preserve the usual primary/helper ratio (2:1 or 3:2), but spend the
    // entire tail in one window rather than reconnecting for a short suffix.
    final denominator = 2 * lanes + (probe ? 4 : 3);
    final block = ((remaining * 2 + denominator - 1) ~/ denominator)
        .clamp(minBlock, (remaining - minGap) ~/ lanes);
    return VideoRangePlan._(lanes, remaining - lanes * block, block);
  }
}

/// Only the primary stream can commit a window. A 206 header reserves nothing:
/// the entire consecutive prefix must be available when the primary reaches it.
class VideoRangeBatch {
  VideoRangeBatch({
    required this.url,
    required this.headers,
    required this.etag,
    required this.total,
    required int received,
    required VideoRangePlan plan,
    required this.onReceived,
  })  : boundary = received + plan.gap,
        length = plan.length {
    final count =
        ((total - boundary + length - 1) ~/ length).clamp(0, plan.lanes);
    _blocks = List.filled(count, null);
    _requests = Future.wait([for (var i = 0; i < count; i++) _read(i)]);
    if (count == 0) cancel();
  }

  final Uri url;
  final Map<String, String> headers;
  final String etag;
  final int total;
  final int boundary;
  final int length;
  final void Function(int) onReceived;
  final _client = IOClient(HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 10));
  late final List<Uint8List?> _blocks;
  late final Future<List<void>> _requests;
  final _result = Completer<int>();
  Future<int> get result => _result.future;
  int received = 0;
  bool _closed = false;

  Future<void> _read(int index) async {
    final start = boundary + index * length;
    final end = (start + length).clamp(0, total);
    final request = http.Request('GET', url);
    request.headers.addAll(headers);
    request.headers[HttpHeaders.rangeHeader] = 'bytes=$start-${end - 1}';
    request.headers[HttpHeaders.ifRangeHeader] = etag;
    request.headers[HttpHeaders.acceptEncodingHeader] = 'identity';
    const timeout = Duration(seconds: 10);
    try {
      final response = await _client.send(request).timeout(timeout);
      if (_closed) return;
      if (response.statusCode != 206 ||
          !mediaIdentityEncoding(response) ||
          strongMediaTag(response.headers[HttpHeaders.etagHeader]) != etag ||
          mediaRangeLength(response, start, end: end - 1) != total) {
        _finish(response.statusCode >= 500 ? 0 : rangeRejected);
        return;
      }
      final bytes = Uint8List(end - start);
      var offset = 0;
      await for (final chunk in response.stream.timeout(timeout)) {
        if (_closed) return;
        if (chunk.length > bytes.length - offset) {
          cancel();
          return;
        }
        bytes.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
        received += chunk.length;
        onReceived(chunk.length);
      }
      if (offset != bytes.length) {
        cancel();
      } else if (!_closed) {
        _blocks[index] = bytes;
      }
    } catch (_) {
      // A speculative miss must not spend the primary download's retry budget.
      cancel();
    }
  }

  List<Uint8List> takeReady() {
    if (_closed) return const [];
    final ready =
        _blocks.takeWhile((b) => b != null).cast<Uint8List>().toList();
    _finish(ready.fold<int>(0, (sum, block) => sum + block.length));
    return ready;
  }

  void cancel() => _finish(0);

  void _finish(int used) {
    if (_closed) return;
    _closed = true;
    _client.close();
    _result.complete(_requests.then((_) => used));
  }
}
