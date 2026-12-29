/// @docImport 'discord_provider.dart';
library;

import 'package:meta/meta.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

/// The images of a Discord activity, for [DiscordProvider.setActivity].
///
/// An image is the key of an art asset uploaded in the Developer Portal, or an
/// `https` URL. The texts are shown when hovering the image.
class DiscordAssets {
  /// The main image.
  final String? largeImage;

  /// Hover text of [largeImage].
  final String? largeText;

  /// The small image in the corner of [largeImage].
  final String? smallImage;

  /// Hover text of [smallImage].
  final String? smallText;

  const DiscordAssets({
    this.largeImage,
    this.largeText,
    this.smallImage,
    this.smallText,
  });
}

/// A link button on a Discord activity, for [DiscordProvider.setActivity].
class DiscordButton {
  /// The text on the button, up to 32 characters.
  final String label;

  /// The page it opens.
  final Uri url;

  const DiscordButton({required this.label, required this.url});
}

/// Someone asking to join the player's party ("Ask to Join" in Discord).
///
/// Received on [DiscordProvider.joinRequests]. Answer once, with [accept] or
/// [reject]; an unanswered request expires in Discord.
class DiscordJoinRequest {
  /// Who is asking.
  final PlayerProfile user;

  final Future<void> Function(bool accepted) _reply;
  var _answered = false;

  /// Created by the provider.
  @internal
  DiscordJoinRequest(this.user, this._reply);

  /// Lets [user] in: Discord sends them a game invite in the direct messages.
  /// Their game receives the join token once they accept it.
  ///
  /// Throws [StateError] if the request was already answered.
  Future<void> accept() => _answer(true);

  /// Turns [user] down.
  ///
  /// Throws [StateError] if the request was already answered.
  Future<void> reject() => _answer(false);

  Future<void> _answer(bool accepted) {
    if (_answered) throw StateError('The join request was already answered.');
    _answered = true;
    return _reply(accepted).onError<Object>((error, stackTrace) {
      _answered = false; // So the game can try again.
      Error.throwWithStackTrace(error, stackTrace);
    });
  }
}
