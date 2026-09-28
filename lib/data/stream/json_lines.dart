import 'dart:async';
import 'dart:convert';

import '../models/json_utils.dart';

/// Splits a byte stream of newline-delimited JSON (image pull progress, the
/// stats stream, the events stream) into decoded objects. Docker sometimes
/// sends two objects in one chunk or one object across chunks.
Stream<Map<String, dynamic>> decodeJsonLines(Stream<List<int>> bytes) {
  return bytes
      .cast<List<int>>()
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .where((line) => line.trim().isNotEmpty)
      .map((line) {
    try {
      return asMap(jsonDecode(line));
    } on FormatException {
      return <String, dynamic>{};
    }
  }).where((map) => map.isNotEmpty);
}
