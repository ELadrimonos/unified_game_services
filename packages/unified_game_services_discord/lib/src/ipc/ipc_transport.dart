import 'dart:typed_data';

/// A byte connection to the local Discord client.
abstract interface class IpcTransport {
  /// Bytes from Discord. Single-subscription; done when Discord disconnects.
  Stream<List<int>> get input;

  /// Writes one encoded frame in a single write.
  Future<void> send(Uint8List frame);

  /// Closes the connection.
  Future<void> close();
}

/// Opens a connection, or throws when no Discord client is listening.
typedef IpcConnector = Future<IpcTransport> Function();
