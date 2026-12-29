import 'dart:io';

import 'ipc_transport.dart';
import 'unix_transport.dart';
import 'windows_transport.dart';

/// Connects to the local Discord client on the current platform.
///
/// With several clients running (Discord and Discord PTB), [firstClient] skips
/// the ones before it. Only useful to test with two accounts.
Future<IpcTransport> connectPlatform({int firstClient = 0}) =>
    Platform.isWindows
    ? connectWindows(firstClient: firstClient)
    : connectUnix(firstClient: firstClient);
