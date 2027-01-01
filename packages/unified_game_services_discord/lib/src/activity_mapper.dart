import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'discord_types.dart';

const _maxLength = 128;

/// Builds the `activity` object of a `SET_ACTIVITY` command.
///
/// Throws [ArgumentError] for values Discord is known to reject. The error
/// never contains the join token.
Map<String, Object?> activityJson(
  RichPresence presence, {
  bool publicParty = false,
  DiscordAssets? assets,
  List<DiscordButton> buttons = const [],
}) {
  _checkText(presence.state, 'state');
  final details = _orNull(presence.details);
  if (details != null) _checkText(details, 'details');
  if (buttons.length > 2) {
    throw ArgumentError.value(buttons.length, 'buttons', 'at most 2');
  }

  final RichPresence(:partyId, :partySize, :partyMax) = presence;
  final joinToken = _orNull(presence.joinToken);
  final hasParty = partySize != null && partyMax != null;
  if (joinToken != null) {
    if (!hasParty || partyId == null) {
      throw ArgumentError(
        'joinToken needs partyId, partySize and partyMax: Discord only offers '
        'to join a party',
      );
    }
    if (joinToken.length > _maxLength) {
      throw ArgumentError(
        'joinToken has ${joinToken.length} characters; Discord allows '
        '$_maxLength',
      );
    }
  }
  final joinable = joinToken != null && partySize! < partyMax!;

  final images = {
    'large_image': ?_orNull(assets?.largeImage),
    'large_text': ?_orNull(assets?.largeText),
    'small_image': ?_orNull(assets?.smallImage),
    'small_text': ?_orNull(assets?.smallText),
  };
  return {
    'state': presence.state,
    'details': ?details,
    if (presence.startedAt case final start?)
      'timestamps': {'start': start.millisecondsSinceEpoch},
    if (images.isNotEmpty) 'assets': images,
    if (hasParty)
      'party': {
        // Discord rejects a party id equal to the join secret, and on Steam
        // both are the lobby id. Every member derives the same hash.
        if (partyId != null) 'id': '${sha256.convert(utf8.encode(partyId))}',
        'size': [partySize, partyMax],
        'privacy': publicParty ? 1 : 0,
      },
    if (joinable) 'secrets': {'join': joinToken},
    // Discord rejects buttons next to secrets.
    if (buttons.isNotEmpty && !joinable)
      'buttons': [
        for (final b in buttons) {'label': b.label, 'url': '${b.url}'},
      ],
  };
}

/// Discord rejects empty strings, so they count as absent.
String? _orNull(String? value) => value == null || value.isEmpty ? null : value;

void _checkText(String value, String name) {
  if (value.length < 2 || value.length > _maxLength) {
    throw ArgumentError.value(
      value,
      name,
      'Discord needs between 2 and $_maxLength characters',
    );
  }
}
