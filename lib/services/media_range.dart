import 'dart:io';

import 'package:http/http.dart' as http;

/// Inclusive HTTP ranges always refer to the original representation.
String? strongMediaTag(String? value) =>
    value != null && RegExp(r'^"[^"\x00-\x20\x7f]*"$').hasMatch(value)
        ? value
        : null;

int? mediaRangeLength(http.StreamedResponse response, int start, {int? end}) {
  final range = response.headers[HttpHeaders.contentRangeHeader] ?? '';
  final parts = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$', caseSensitive: false)
      .firstMatch(range);
  if (parts == null) return null;
  final total = int.tryParse(parts[3]!);
  if (total == null || total <= start) return null;
  final last = end ?? total - 1;
  final length = response.contentLength;
  if (last < start ||
      last >= total ||
      int.tryParse(parts[1]!) != start ||
      int.tryParse(parts[2]!) != last ||
      (length != null && length != last - start + 1)) {
    return null;
  }
  return total;
}

bool mediaIdentityEncoding(http.StreamedResponse response) =>
    (response.headers[HttpHeaders.contentEncodingHeader] ?? 'identity')
        .toLowerCase() ==
    'identity';

bool confirmedMediaEnd(
        http.StreamedResponse response, int bytes, String? previousTag) =>
    bytes > 0 &&
    previousTag != null &&
    previousTag == strongMediaTag(response.headers[HttpHeaders.etagHeader]) &&
    response.headers[HttpHeaders.contentRangeHeader] == 'bytes */$bytes';
