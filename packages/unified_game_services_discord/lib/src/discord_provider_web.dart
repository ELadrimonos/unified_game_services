import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'discord_types.dart';

const String _kWebError =
    'DiscordProvider is desktop-only (it talks to the local Discord client) '
    'and is not available on web. Register it only when '
    'DiscordProvider.isSupported is true.';

/// The web stub of the desktop `DiscordProvider`.
///
/// It mirrors the public members so code that references [DiscordProvider]
/// still compiles on web. The constructor always throws [UnsupportedError].
class DiscordProvider extends UnifiedGameServicesPlatform {
  /// Always throws [UnsupportedError]: Discord is desktop-only.
  DiscordProvider({required this.applicationId, this.publicParty = false}) {
    throw UnsupportedError(_kWebError);
  }

  /// Whether Discord is supported on the current platform. Always `false` on
  /// web.
  static bool get isSupported => false;

  /// The Discord application id.
  final String applicationId;

  /// Whether advertised parties are public.
  final bool publicParty;

  @override
  String get providerId => 'discord';

  /// Always throws [UnsupportedError].
  Stream<DiscordJoinRequest> get joinRequests =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError].
  Future<void> setActivity(
    RichPresence presence, {
    DiscordAssets? assets,
    List<DiscordButton> buttons = const [],
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError].
  Future<void> registerLaunchCommand({String? command, int? steamAppId}) =>
      throw UnsupportedError(_kWebError);
}
