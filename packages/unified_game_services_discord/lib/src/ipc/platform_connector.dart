import 'ipc_transport.dart';
import 'unix_transport.dart';

/// Connects to the local Discord client on the current platform.
Future<IpcTransport> connectPlatform() => connectUnix();
