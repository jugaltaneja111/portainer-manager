import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../models/live.dart';

/// Decodes the body of `GET /containers/{id}/logs` into lines.
///
/// Containers without a TTY send Docker's multiplexed stream: each frame is an
/// 8-byte header `[stream, 0, 0, 0, size(uint32 big-endian)]` followed by
/// `size` bytes, where stream 1 is stdout and 2 is stderr. Containers with a
/// TTY send raw bytes. Frames and UTF-8 sequences can be split across network
/// chunks, so bytes are buffered until complete.
class DockerLogDecoder extends StreamTransformerBase<List<int>, LogLine> {
  const DockerLogDecoder({required this.tty, this.timestamps = false});

  final bool tty;

  /// Each line starts with an RFC 3339 timestamp and a space.
  final bool timestamps;

  @override
  Stream<LogLine> bind(Stream<List<int>> stream) {
    return Stream<LogLine>.eventTransformed(
      stream,
      (sink) => _LogSink(sink, tty: tty, timestamps: timestamps),
    );
  }

  /// Decodes a complete body in one go (non-follow requests).
  static List<LogLine> decodeAll(
    List<int> bytes, {
    required bool tty,
    bool timestamps = false,
  }) {
    final lines = <LogLine>[];
    final sink = _LogSink(
      _ListSink(lines),
      tty: tty,
      timestamps: timestamps,
    );
    sink.add(bytes);
    sink.close();
    return lines;
  }
}

class _ListSink implements EventSink<LogLine> {
  _ListSink(this.lines);

  final List<LogLine> lines;

  @override
  void add(LogLine event) => lines.add(event);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);

  @override
  void close() {}
}

class _LogSink implements EventSink<List<int>> {
  _LogSink(this._out, {required this.tty, required this.timestamps});

  final EventSink<LogLine> _out;
  final bool tty;
  final bool timestamps;

  final BytesBuilder _pending = BytesBuilder(copy: false);

  /// Set once the body turns out not to be multiplexed.
  bool _raw = false;

  /// Undecoded bytes of an unfinished line, per stream (1 = out, 2 = err).
  final Map<int, BytesBuilder> _partial = {
    1: BytesBuilder(copy: false),
    2: BytesBuilder(copy: false),
  };

  @override
  void add(List<int> chunk) {
    if (tty || _raw) {
      _appendPayload(1, chunk);
      return;
    }
    _pending.add(chunk);
    final buffer = _pending.takeBytes();
    var offset = 0;
    while (buffer.length - offset >= 8) {
      final header = ByteData.sublistView(buffer, offset, offset + 8);
      final streamType = header.getUint8(0);
      final size = header.getUint32(4, Endian.big);
      // Anything that is not a valid header means the container actually has
      // a TTY (or the stream is raw); fall back to treating it as raw text.
      if (streamType > 2 ||
          header.getUint8(1) != 0 ||
          header.getUint8(2) != 0) {
        _raw = true;
        _appendPayload(1, buffer.sublist(offset));
        offset = buffer.length;
        break;
      }
      if (buffer.length - offset - 8 < size) break;
      final start = offset + 8;
      _appendPayload(
        streamType == 2 ? 2 : 1,
        Uint8List.sublistView(buffer, start, start + size),
      );
      offset = start + size;
    }
    if (offset < buffer.length) {
      _pending.add(Uint8List.sublistView(buffer, offset));
    }
  }

  void _appendPayload(int streamType, List<int> payload) {
    final partial = _partial[streamType]!;
    var start = 0;
    for (var i = 0; i < payload.length; i++) {
      if (payload[i] == 0x0A) {
        partial.add(payload.sublist(start, i));
        _emit(streamType, partial.takeBytes());
        start = i + 1;
      }
    }
    if (start < payload.length) {
      partial.add(payload.sublist(start));
    }
  }

  void _emit(int streamType, List<int> bytes) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.endsWith('\r')) text = text.substring(0, text.length - 1);
    DateTime? time;
    if (timestamps) {
      final space = text.indexOf(' ');
      if (space > 0) {
        time = DateTime.tryParse(text.substring(0, space))?.toLocal();
        if (time != null) text = text.substring(space + 1);
      }
    }
    _out.add(LogLine(text, stderr: streamType == 2, timestamp: time));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _out.addError(error, stackTrace);

  @override
  void close() {
    for (final entry in _partial.entries) {
      if (entry.value.isNotEmpty) _emit(entry.key, entry.value.takeBytes());
    }
    _out.close();
  }
}
