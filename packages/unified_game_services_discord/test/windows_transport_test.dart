@TestOn('windows')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/ipc/windows_transport.dart';

final _kernel32 = DynamicLibrary.open('kernel32.dll');
final _createNamedPipe = _kernel32
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Uint32,
        Pointer<Void>,
      ),
      int Function(Pointer<Utf16>, int, int, int, int, int, int, Pointer<Void>)
    >('CreateNamedPipeW');
final _readFile = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, IntPtr),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, int)
    >('ReadFile');
final _writeFile = _kernel32
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, IntPtr),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, int)
    >('WriteFile');
final _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

/// A named pipe standing in for Discord. A client can connect as soon as it is
/// created.
class PipeServer {
  PipeServer(String name)
    : _handle = using(
        (arena) => _createNamedPipe(
          name.toNativeUtf16(allocator: arena),
          3, // PIPE_ACCESS_DUPLEX
          0, // byte mode, blocking
          1,
          4096,
          4096,
          0,
          nullptr,
        ),
      ) {
    if (_handle == -1) throw StateError('CreateNamedPipeW failed');
  }

  final int _handle;

  void write(List<int> bytes) => using((arena) {
    final buffer = arena<Uint8>(bytes.length);
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    _writeFile(_handle, buffer, bytes.length, arena<Uint32>(), 0);
  });

  /// Blocks until something arrives.
  List<int> read() => using((arena) {
    final buffer = arena<Uint8>(4096);
    final count = arena<Uint32>();
    _readFile(_handle, buffer, 4096, count, 0);
    return List.of(buffer.asTypedList(count.value));
  });

  void close() => _closeHandle(_handle);
}

void main() {
  late String prefix;
  setUp(() => prefix = '\\\\.\\pipe\\ugs-$pid-${Random().nextInt(1 << 32)}-');

  test('exchanges bytes and ends when the server closes', () async {
    final server = PipeServer('${prefix}3');
    final transport = await connectWindows(prefix: prefix);
    final input = StreamIterator(transport.input);
    await transport.send(Uint8List.fromList([1, 2, 3]));
    expect(server.read(), [1, 2, 3]);
    server.write([4, 5]);
    expect(await input.moveNext(), isTrue);
    expect(input.current, [4, 5]);
    server.close();
    expect(await input.moveNext(), isFalse);
    await transport.close();
  });

  test('closes while idle', () async {
    final server = PipeServer('${prefix}0');
    final transport = await connectWindows(prefix: prefix);
    final done = transport.input.drain<void>();
    await transport.close().timeout(const Duration(seconds: 2));
    await done;
    server.close();
  });

  test('throws SocketException when Discord is not there', () {
    expect(connectWindows(prefix: prefix), throwsA(isA<SocketException>()));
  });
}
