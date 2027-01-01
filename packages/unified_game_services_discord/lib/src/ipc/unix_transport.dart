import 'dart:io';
import 'dart:typed_data';

import 'ipc_transport.dart';

/// Where Discord may be listening, in the order to try.
///
/// Discord uses the first of `XDG_RUNTIME_DIR`, `TMPDIR`, `TMP`, `TEMP` and
/// `/tmp`. The Flatpak and Snap builds put the socket in a subdirectory.
List<String> unixSocketPaths(
  Map<String, String> environment, {
  String fallbackDirectory = '/tmp',
  int firstClient = 0,
}) {
  final directories = <String>{
    for (final name in const ['XDG_RUNTIME_DIR', 'TMPDIR', 'TMP', 'TEMP'])
      if (environment[name] case final dir? when dir.isNotEmpty)
        dir.replaceFirst(RegExp(r'/+$'), ''),
    fallbackDirectory,
  };
  return [
    for (final dir in directories)
      for (final sub in const [
        '',
        '/app/com.discordapp.Discord',
        '/snap.discord',
      ])
        for (var i = firstClient; i < 10; i++) '$dir$sub/discord-ipc-$i',
  ];
}

/// Connects to the first Discord client listening on a Unix socket.
///
/// Throws [SocketException] when there is none.
Future<IpcTransport> connectUnix({
  Map<String, String>? environment,
  String fallbackDirectory = '/tmp',
  int firstClient = 0,
}) async {
  final paths = unixSocketPaths(
    environment ?? Platform.environment,
    fallbackDirectory: fallbackDirectory,
    firstClient: firstClient,
  );
  for (final path in paths) {
    try {
      return _UnixTransport(
        await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        ),
      );
    } on SocketException {
      continue;
    }
  }
  throw const SocketException('No Discord client is listening');
}

class _UnixTransport implements IpcTransport {
  _UnixTransport(this._socket) {
    // Write failures also end `input`, which is what callers watch.
    _socket.done.ignore();
  }

  final Socket _socket;

  @override
  Stream<List<int>> get input => _socket;

  @override
  Future<void> send(Uint8List frame) async => _socket.add(frame);

  @override
  Future<void> close() async => _socket.destroy();
}
