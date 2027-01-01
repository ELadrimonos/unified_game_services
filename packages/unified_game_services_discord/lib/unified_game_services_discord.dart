/// A Discord provider for `unified_game_services`: rich presence, game invites
/// and joins through the Discord client running on the player's computer.
///
/// Works on **desktop only** (Windows, macOS, Linux) and needs no native
/// library. On web this entry point exports a stub whose constructor throws
/// [UnsupportedError], so importing the package never breaks a web build.
library;

// The real provider is the default so that dartdoc documents it, not the stub.
export 'src/discord_provider.dart'
    if (dart.library.js_interop) 'src/discord_provider_web.dart';
export 'src/discord_types.dart';
