import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ipc_transport.dart';

/// Connects to the first Discord client listening on a Windows named pipe
/// ([prefix] followed by 0 to 9).
///
/// `dart:io` has no named-pipe client, so this calls `kernel32` from a worker
/// isolate, where a slow write cannot stall the game. Throws [SocketException]
/// when there is no pipe.
Future<IpcTransport> connectWindows({
  String prefix = r'\\.\pipe\discord-ipc-',
  int firstClient = 0,
}) async {
  final messages = ReceivePort();
  final transport = _WindowsTransport(messages);
  await Isolate.spawn(
    _serve,
    (messages.sendPort, prefix, firstClient),
    // Sends null when the worker ends, for whatever reason.
    onExit: messages.sendPort,
    debugName: 'discord-ipc',
  );
  if (await transport._connected.future) return transport;
  throw const SocketException('No Discord client is listening');
}

class _WindowsTransport implements IpcTransport {
  _WindowsTransport(this._messages) {
    _messages.listen((message) {
      switch (message) {
        case final SendPort worker:
          _worker = worker;
          _connected.complete(true);
        case final Uint8List bytes:
          _input.add(bytes);
        case null:
          _end();
      }
    });
  }

  final ReceivePort _messages;
  final _connected = Completer<bool>();
  final _input = StreamController<List<int>>();
  final _ended = Completer<void>();
  SendPort? _worker;

  @override
  Stream<List<int>> get input => _input.stream;

  @override
  Future<void> send(Uint8List frame) async => _worker?.send(frame);

  @override
  Future<void> close() {
    _worker?.send(null);
    // The worker cannot answer while Discord blocks a write.
    return _ended.future.timeout(const Duration(seconds: 1), onTimeout: _end);
  }

  void _end() {
    if (_ended.isCompleted) return;
    _ended.complete();
    _worker = null;
    _messages.close();
    unawaited(_input.close());
    if (!_connected.isCompleted) _connected.complete(false);
  }
}

/// Worker entry point: owns the pipe handle until either side closes.
void _serve((SendPort, String, int) arguments) {
  final (main, prefix, firstClient) = arguments;
  final pipe = _Pipe.open(prefix, firstClient);
  if (pipe == null) return;
  final commands = ReceivePort();
  late final Timer poll;
  void stop() {
    poll.cancel();
    commands.close();
    pipe.close();
  }

  // Polling, because a blocking ReadFile would also block every WriteFile on
  // the same synchronous handle.
  poll = Timer.periodic(const Duration(milliseconds: 50), (_) {
    final bytes = pipe.readAvailable();
    if (bytes == null) {
      stop();
    } else if (bytes.isNotEmpty) {
      main.send(bytes);
    }
  });
  commands.listen((message) {
    if (message is! Uint8List || !pipe.write(message)) stop();
  });
  main.send(commands.sendPort);
}

/// A client handle to a named pipe.
class _Pipe {
  _Pipe._(this._handle);

  static const _genericReadWrite = 0xC0000000;
  static const _openExisting = 3;
  static const _invalidHandle = -1;

  final int _handle;

  static _Pipe? open(String prefix, int firstClient) {
    for (var i = firstClient; i < 10; i++) {
      final handle = using(
        (arena) => _createFile(
          '$prefix$i'.toNativeUtf16(allocator: arena),
          _genericReadWrite,
          0,
          nullptr,
          _openExisting,
          0,
          0,
        ),
      );
      if (handle != _invalidHandle) return _Pipe._(handle);
    }
    return null;
  }

  /// The bytes waiting in the pipe, or `null` once it is broken.
  Uint8List? readAvailable() => using((arena) {
    final count = arena<Uint32>();
    if (_peekNamedPipe(_handle, nullptr, 0, nullptr, count, nullptr) == 0) {
      return null;
    }
    final available = count.value;
    if (available == 0) return Uint8List(0);
    final buffer = arena<Uint8>(available);
    if (_readFile(_handle, buffer, available, count, nullptr) == 0) return null;
    return Uint8List.fromList(buffer.asTypedList(count.value));
  });

  /// Writes [bytes] in one call; `false` if the pipe is broken.
  bool write(Uint8List bytes) => using((arena) {
    final buffer = arena<Uint8>(bytes.length);
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    final written = arena<Uint32>();
    return _writeFile(_handle, buffer, bytes.length, written, nullptr) != 0 &&
        written.value == bytes.length;
  });

  void close() => _closeHandle(_handle);
}

final _kernel32 = DynamicLibrary.open('kernel32.dll');

final _createFile = _kernel32
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Pointer<Void>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
    >('CreateFileW');

final _peekNamedPipe = _kernel32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Void>,
        Uint32,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        Pointer<Void>,
        int,
        Pointer<Uint32>,
        Pointer<Uint32>,
        Pointer<Uint32>,
      )
    >('PeekNamedPipe');

final _readFile = _kernel32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Uint8>,
        Uint32,
        Pointer<Uint32>,
        Pointer<Void>,
      ),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
    >('ReadFile');

final _writeFile = _kernel32
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Uint8>,
        Uint32,
        Pointer<Uint32>,
        Pointer<Void>,
      ),
      int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
    >('WriteFile');

final _closeHandle = _kernel32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
