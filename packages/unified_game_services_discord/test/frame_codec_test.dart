import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/ipc/frame_codec.dart';

void main() {
  int uint32(List<int> b, int at) =>
      ByteData.sublistView(Uint8List.fromList(b)).getUint32(at, Endian.little);

  test('encodes opcode and length as little-endian uint32', () {
    final bytes = encodeFrame(const IpcFrame(IpcOpcode.handshake, {'v': 1}));
    expect(bytes.sublist(0, 8), [0, 0, 0, 0, 7, 0, 0, 0]);
    expect(utf8.decode(bytes.sublist(8)), '{"v":1}');
    expect(encodeFrame(const IpcFrame(IpcOpcode.pong, {})).first, 4);
  });

  test('length counts UTF-8 bytes', () {
    const payload = {'s': 'ñ🎮'};
    final bytes = encodeFrame(const IpcFrame(IpcOpcode.frame, payload));
    expect(uint32(bytes, 4), utf8.encode(jsonEncode(payload)).length);
    expect(FrameDecoder().add(bytes).single.payload, payload);
  });

  test('decodes a frame split at every byte offset', () {
    final bytes = encodeFrame(const IpcFrame(IpcOpcode.frame, {'s': 'ñ🎮'}));
    for (var i = 1; i < bytes.length; i++) {
      final decoder = FrameDecoder();
      expect(decoder.add(bytes.sublist(0, i)), isEmpty, reason: 'split $i');
      expect(decoder.add(bytes.sublist(i)).single.payload, {'s': 'ñ🎮'});
    }
  });

  test('decodes two frames in one chunk', () {
    final frames = FrameDecoder().add([
      ...encodeFrame(const IpcFrame(IpcOpcode.ping, {'a': 1})),
      ...encodeFrame(const IpcFrame(IpcOpcode.close, {'b': 2})),
    ]);
    expect(frames.map((f) => f.opcode), [IpcOpcode.ping, IpcOpcode.close]);
    expect(frames.map((f) => f.payload), [
      {'a': 1},
      {'b': 2},
    ]);
  });

  Uint8List header(int opcode, int length) =>
      (ByteData(8)
            ..setUint32(0, opcode, Endian.little)
            ..setUint32(4, length, Endian.little))
          .buffer
          .asUint8List();

  test('rejects a length above 1 MiB, an unknown opcode and non-objects', () {
    expect(
      () => FrameDecoder().add(header(1, 1024 * 1024 + 1)),
      throwsFormatException,
    );
    expect(() => FrameDecoder().add(header(9, 0)), throwsFormatException);
    expect(
      () => FrameDecoder().add([...header(1, 2), ...utf8.encode('[]')]),
      throwsFormatException,
    );
  });
}
