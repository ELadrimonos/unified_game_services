import 'dart:async';

import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'frame_codec.dart';
import 'ipc_transport.dart';

/// An event Discord sent on its own.
typedef RpcDispatch = ({String event, Map<String, Object?> data});

/// Discord's RPC protocol over one [IpcTransport].
class RpcClient {
  RpcClient._(this._transport) {
    _input = _transport.input.listen(
      _onData,
      onError: (Object _) => _shutDown('The connection to Discord failed'),
      onDone: () => _shutDown('Discord closed the connection'),
    );
  }

  static const _replyTimeout = Duration(seconds: 5);

  final IpcTransport _transport;
  final _decoder = FrameDecoder();
  final _ready = Completer<Map<String, Object?>>();
  final _replies = <String, Completer<Map<String, Object?>>>{};
  final _dispatches = StreamController<RpcDispatch>();
  final _done = Completer<void>();
  late final StreamSubscription<List<int>> _input;
  var _nonce = 0;

  /// The signed-in Discord user, as sent in `READY`.
  late final Map<String, Object?> user;

  /// Events in arrival order. Single-subscription; buffered until listened to.
  Stream<RpcDispatch> get dispatches => _dispatches.stream;

  /// Completes when the connection ends, for whatever reason.
  Future<void> get done => _done.future;

  /// Shakes hands as [applicationId]. On failure the transport is closed.
  static Future<RpcClient> connect(
    IpcTransport transport,
    String applicationId,
  ) async {
    final client = RpcClient._(transport);
    try {
      // Handled below; without this a close before the await is unhandled.
      client._ready.future.ignore();
      await client._send(IpcOpcode.handshake, {
        'v': 1,
        'client_id': applicationId,
      });
      final ready = await client._ready.future.timeout(_replyTimeout);
      client.user = ready['user']! as Map<String, Object?>;
      return client;
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  /// Sends a command and returns its reply's data.
  ///
  /// Throws [PlatformOperationException] when Discord answers with an error and
  /// [NetworkException] when it goes away or does not answer.
  Future<Map<String, Object?>> command(
    String cmd, {
    Map<String, Object?>? args,
    String? evt,
  }) async {
    if (_done.isCompleted) {
      throw const NetworkException('Not connected to Discord');
    }
    final nonce = '${++_nonce}';
    final reply = _replies[nonce] = Completer();
    reply.future.ignore();
    try {
      await _send(IpcOpcode.frame, {
        'cmd': cmd,
        'args': ?args,
        'evt': ?evt,
        'nonce': nonce,
      });
      return await reply.future.timeout(_replyTimeout);
    } on TimeoutException catch (e) {
      throw NetworkException('Discord did not answer $cmd', e);
    } finally {
      _replies.remove(nonce);
    }
  }

  Future<void> close() => _shutDown('Disconnected');

  Future<void> _send(IpcOpcode opcode, Map<String, Object?> payload) =>
      _transport.send(encodeFrame(IpcFrame(opcode, payload)));

  void _onData(List<int> chunk) {
    try {
      _decoder.add(chunk).forEach(_onFrame);
    } on FormatException {
      _shutDown('Discord sent an invalid message');
    }
  }

  void _onFrame(IpcFrame frame) {
    final IpcFrame(:opcode, :payload) = frame;
    switch (opcode) {
      case IpcOpcode.ping:
        _send(IpcOpcode.pong, payload).ignore();
      case IpcOpcode.close:
        _shutDown(
          '${payload['message'] ?? 'Discord closed the connection'}',
          code: payload['code'],
        );
      case IpcOpcode.frame:
        _onMessage(payload);
      case IpcOpcode.handshake || IpcOpcode.pong:
        break;
    }
  }

  void _onMessage(Map<String, Object?> message) {
    final data = switch (message['data']) {
      final Map<String, Object?> map => map,
      _ => const <String, Object?>{},
    };
    final event = message['evt'];
    if (_replies[message['nonce']] case final reply? when !reply.isCompleted) {
      if (event == 'ERROR') {
        reply.completeError(
          PlatformOperationException(
            '${data['message']}',
            code: '${data['code']}',
          ),
        );
      } else {
        reply.complete(data);
      }
    } else if (event == 'READY') {
      if (_ready.isCompleted) return;
      if (data['user'] is Map<String, Object?>) {
        _ready.complete(data);
      } else {
        _shutDown('Discord did not say who is signed in');
      }
    } else if (event is String && !_dispatches.isClosed) {
      _dispatches.add((event: event, data: data));
    }
  }

  Future<void> _shutDown(String reason, {Object? code}) async {
    if (_done.isCompleted) return;
    _done.complete();
    final error = PlatformOperationException(
      reason,
      code: code == null ? null : '$code',
    );
    if (!_ready.isCompleted) _ready.completeError(error);
    for (final reply in _replies.values) {
      if (!reply.isCompleted) reply.completeError(NetworkException(reason));
    }
    unawaited(_dispatches.close());
    unawaited(_input.cancel());
    await _transport.close();
  }
}
