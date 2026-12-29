import 'dart:async';
import 'dart:typed_data';

import 'package:unified_game_services_discord/src/ipc/frame_codec.dart';
import 'package:unified_game_services_discord/src/ipc/ipc_transport.dart';

const appId = '123456789012345678';

/// The Discord side of one connection. Answers the handshake with READY and
/// every command with success unless told otherwise.
class FakeDiscord implements IpcTransport {
  FakeDiscord({this.ready = true});

  /// Whether the handshake is answered.
  bool ready;

  /// Command name to the error it is answered with.
  final errors = <String, ({int code, String message})>{};

  final received = <IpcFrame>[];
  final _input = StreamController<List<int>>();
  final _decoder = FrameDecoder();
  var closed = false;

  Map<String, Object?> user = {
    'id': '42',
    'username': 'ana',
    'global_name': 'Ana',
    'avatar': 'abc',
  };

  /// Payloads of the received commands, optionally only those called [name].
  List<Map<String, Object?>> commands([String? name]) => [
    for (final f in received)
      if (f.opcode == IpcOpcode.frame &&
          (name == null || f.payload['cmd'] == name))
        f.payload,
  ];

  /// The `activity` of every SET_ACTIVITY, in order.
  List<Map<String, Object?>?> get activities => [
    for (final c in commands('SET_ACTIVITY'))
      (c['args']! as Map)['activity'] as Map<String, Object?>?,
  ];

  void push(IpcOpcode opcode, Map<String, Object?> payload) =>
      _input.add(encodeFrame(IpcFrame(opcode, payload)));

  void dispatch(String event, Map<String, Object?> data) =>
      push(IpcOpcode.frame, {'cmd': 'DISPATCH', 'evt': event, 'data': data});

  /// Discord quits.
  void drop() => unawaited(_input.close());

  @override
  Stream<List<int>> get input => _input.stream;

  @override
  Future<void> send(Uint8List bytes) async {
    for (final frame in _decoder.add(bytes)) {
      received.add(frame);
      if (frame.opcode == IpcOpcode.handshake) {
        if (ready) dispatch('READY', {'v': 1, 'user': user});
      } else if (frame.opcode == IpcOpcode.frame) {
        final cmd = frame.payload['cmd']! as String;
        final error = errors[cmd];
        push(IpcOpcode.frame, {
          'cmd': cmd,
          'nonce': frame.payload['nonce'],
          'evt': error == null ? null : 'ERROR',
          'data': error == null
              ? null
              : {'code': error.code, 'message': error.message},
        });
      }
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_input.isClosed) unawaited(_input.close());
  }
}
