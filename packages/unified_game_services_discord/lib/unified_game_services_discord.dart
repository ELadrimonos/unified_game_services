/// A Discord provider for `unified_game_services`: rich presence, game invites
/// and joins through the Discord client running on the player's computer.
///
/// Works on **desktop only** (Windows, macOS, Linux) and needs no native
/// library. On web this entry point exports a stub whose constructor throws
/// [UnsupportedError], so importing the package never breaks a web build.
library;

export 'src/discord_provider_web.dart'
    if (dart.library.io) 'src/discord_provider.dart';
export 'src/discord_types.dart';
