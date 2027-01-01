@TestOn('!windows')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/ipc/frame_codec.dart';
import 'package:unified_game_services_discord/src/ipc/unix_transport.dart';

void main() {
  test('socket paths follow the environment, then /tmp', () {
    final paths = unixSocketPaths({
      'XDG_RUNTIME_DIR': '/run/user/1',
      'TMPDIR': '/var/t/',
      'TMP': '/run/user/1',
      'TEMP': '/temp',
    });
    expect(paths.first, '/run/user/1/discord-ipc-0');
    expect(paths[9], '/run/user/1/discord-ipc-9');
    expect(
      paths,
      containsAllInOrder([
        '/run/user/1/app/com.discordapp.Discord/discord-ipc-0',
        '/run/user/1/snap.discord/discord-ipc-0',
        '/var/t/discord-ipc-0',
        '/temp/discord-ipc-0',
        '/tmp/discord-ipc-0',
      ]),
    );
    expect(paths.toSet(), hasLength(paths.length));
  });

  group('with a temporary directory', () {
    late Directory dir;
    setUp(() => dir = Directory('/tmp').createTempSync('ugs'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('connects to the first live socket and exchanges a frame', () async {
      final server = await ServerSocket.bind(
        InternetAddress(
          '${dir.path}/discord-ipc-3',
          type: InternetAddressType.unix,
        ),
        0,
      );
      final accepted = server.first;
      final transport = await connectUnix(
        environment: {'XDG_RUNTIME_DIR': dir.path},
      );
      final peer = await accepted;
      await transport.send(
        encodeFrame(const IpcFrame(IpcOpcode.frame, {'a': 1})),
      );
      expect(FrameDecoder().add(await peer.first).single.payload, {'a': 1});
      final input = transport.input.toList();
      peer.add([1, 2, 3]);
      await peer.flush();
      peer.destroy();
      expect((await input).expand((c) => c), [1, 2, 3]);
      await transport.close();
    });

    test('throws SocketException when Discord is not there', () {
      expect(
        connectUnix(
          environment: {'XDG_RUNTIME_DIR': dir.path},
          fallbackDirectory: dir.path,
        ),
        throwsA(isA<SocketException>()),
      );
    });
  });
}
