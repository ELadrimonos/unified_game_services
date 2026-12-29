import 'dart:convert';
import 'dart:typed_data';

/// The frame types of Discord's IPC protocol, in wire order (0 to 4).
enum IpcOpcode { handshake, frame, close, ping, pong }

/// One IPC message: an [opcode] and a JSON object.
class IpcFrame {
  const IpcFrame(this.opcode, this.payload);

  final IpcOpcode opcode;
  final Map<String, Object?> payload;
}

const _headerLength = 8;
const _maxPayloadLength = 1024 * 1024;

/// Encodes [frame] as opcode, byte length (both little-endian uint32) and
/// UTF-8 JSON, in one buffer: Discord requires a single write per frame.
Uint8List encodeFrame(IpcFrame frame) {
  final json = utf8.encode(jsonEncode(frame.payload));
  final bytes = Uint8List(_headerLength + json.length);
  ByteData.sublistView(bytes)
    ..setUint32(0, frame.opcode.index, Endian.little)
    ..setUint32(4, json.length, Endian.little);
  return bytes..setAll(_headerLength, json);
}

/// Splits a byte stream back into frames.
class FrameDecoder {
  Uint8List _pending = Uint8List(0);

  /// Adds [chunk] and returns the frames it completes.
  ///
  /// Throws [FormatException] on a malformed frame; the stream is then out of
  /// step and the connection must be dropped.
  List<IpcFrame> add(List<int> chunk) {
    final bytes = Uint8List(_pending.length + chunk.length)
      ..setAll(0, _pending)
      ..setAll(_pending.length, chunk);
    final frames = <IpcFrame>[];
    var at = 0;
    while (bytes.length - at >= _headerLength) {
      final header = ByteData.sublistView(bytes, at, at + _headerLength);
      final opcode = header.getUint32(0, Endian.little);
      final length = header.getUint32(4, Endian.little);
      if (opcode >= IpcOpcode.values.length || length > _maxPayloadLength) {
        throw FormatException('Bad IPC header (opcode $opcode, $length bytes)');
      }
      final end = at + _headerLength + length;
      if (bytes.length < end) break;
      final json = jsonDecode(
        utf8.decode(Uint8List.sublistView(bytes, at + _headerLength, end)),
      );
      if (json is! Map<String, Object?>) {
        throw const FormatException('IPC payload is not a JSON object');
      }
      frames.add(IpcFrame(IpcOpcode.values[opcode], json));
      at = end;
    }
    _pending = bytes.sublist(at);
    return frames;
  }
}
