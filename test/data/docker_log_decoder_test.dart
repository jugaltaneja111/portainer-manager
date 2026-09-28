import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/live.dart';
import 'package:ptmanager/data/stream/docker_log_decoder.dart';

List<int> frame(int stream, String text) {
  final payload = utf8.encode(text);
  final header = ByteData(8)
    ..setUint8(0, stream)
    ..setUint32(4, payload.length, Endian.big);
  return [...header.buffer.asUint8List(), ...payload];
}

Future<List<LogLine>> decodeChunks(
  List<List<int>> chunks, {
  bool tty = false,
  bool timestamps = false,
}) =>
    Stream.fromIterable(chunks)
        .transform(DockerLogDecoder(tty: tty, timestamps: timestamps))
        .toList();

void main() {
  test('decodes interleaved stdout and stderr frames', () {
    final bytes = [
      ...frame(1, 'tick 1\n'),
      ...frame(2, 'err 1\n'),
      ...frame(1, 'tick 2\n'),
    ];
    final lines = DockerLogDecoder.decodeAll(bytes, tty: false);
    expect(lines.map((l) => l.text), ['tick 1', 'err 1', 'tick 2']);
    expect(lines.map((l) => l.stderr), [false, true, false]);
  });

  test('handles frames and UTF-8 split across chunks', () async {
    final bytes = [...frame(1, 'héllo wörld\n'), ...frame(2, 'ünïcode\n')];
    // Split at every byte to hit every boundary.
    final chunks = [
      for (final b in bytes) [b]
    ];
    final lines = await decodeChunks(chunks);
    expect(lines.map((l) => l.text), ['héllo wörld', 'ünïcode']);
    expect(lines.last.stderr, isTrue);
  });

  test('a line spread over several frames is joined', () async {
    final lines = await decodeChunks([
      frame(1, 'part one, '),
      frame(1, 'part two\nnext'),
      frame(1, ' line\n'),
    ]);
    expect(lines.map((l) => l.text), ['part one, part two', 'next line']);
  });

  test('TTY output is raw text', () {
    final lines = DockerLogDecoder.decodeAll(
      utf8.encode('one\r\ntwo\nthree'),
      tty: true,
    );
    expect(lines.map((l) => l.text), ['one', 'two', 'three']);
  });

  test('falls back to raw text when the body is not multiplexed', () async {
    final lines = await decodeChunks([
      utf8.encode('plain output that is not framed\n'),
      utf8.encode('second chunk\n'),
    ]);
    expect(lines.map((l) => l.text),
        ['plain output that is not framed', 'second chunk']);
  });

  test('parses timestamps when requested', () {
    final lines = DockerLogDecoder.decodeAll(
      frame(1, '2026-09-28T10:43:45.415568479Z tick 12\n'),
      tty: false,
      timestamps: true,
    );
    expect(lines.single.text, 'tick 12');
    expect(lines.single.timestamp!.toUtc().year, 2026);
    expect(lines.single.timestamp!.toUtc().second, 45);
  });
}
