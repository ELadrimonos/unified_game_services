/// @docImport 'unified_game_services_base.dart';
library;

import 'dart:async';

import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'multi_provider_result.dart';

/// A lobby being shown in the player's presence, so friends can join it from
/// the provider's own UI.
///
/// Created by [UnifiedGameServices.advertiseLobby]. While [isActive] it follows
/// the lobby, through its events and the facade calls that return it, and
/// republishes the presence when the party changes. It
/// ends when [stop] is called, the lobby closes, the player leaves it through
/// the facade, another lobby is advertised, or the facade is disposed.
abstract interface class LobbyAdvertisement {
  /// The latest known state of the advertised lobby.
  Lobby get lobby;

  /// Whether the lobby is still being advertised.
  bool get isActive;

  /// The outcome of the most recent publication, one entry per provider with
  /// [GameCapability.presence].
  MultiProviderOperationResult<void> get lastResult;

  /// Replaces the text and start time shown with the lobby.
  ///
  /// The party fields and the join token of [presence] are ignored: they always
  /// come from [lobby]. Does nothing once the advertisement has ended.
  Future<void> update(RichPresence presence);

  /// Stops advertising and clears the presence, unless the game has replaced it
  /// with its own `setPresence` or `clearPresence` since the last publication.
  ///
  /// Does nothing if the advertisement has already ended, so it never clears
  /// the presence of a newer one.
  Future<void> stop();
}

/// The facade's implementation of [LobbyAdvertisement]; not exported.
class LobbyAdvertiser implements LobbyAdvertisement {
  LobbyAdvertiser({
    required this._lobby,
    required this._presence,
    required this._joinToken,
    required this._publish,
    required this._clear,
    required this._tag,
  });

  final Future<MultiProviderOperationResult<void>> Function(RichPresence)
  _publish;
  final Future<MultiProviderOperationResult<void>> Function() _clear;
  final Lobby Function(Lobby) _tag;

  /// Published instead of the lobby's own token, if given.
  final String? _joinToken;

  Lobby _lobby;
  RichPresence _presence;
  RichPresence? _published;
  var _replaced = false;
  StreamSubscription<GameServiceEvent>? _events;

  /// Publications run one at a time, so a slow one never lands after a newer.
  Future<void> _queue = Future.value();

  @override
  Lobby get lobby => _lobby;

  @override
  bool isActive = true;

  @override
  late MultiProviderOperationResult<void> lastResult;

  /// Follows [events] and publishes once [previous] is out of the way.
  Future<void> start(Stream<GameServiceEvent> events, Future<void>? previous) {
    _events = events.listen(_onEvent);
    if (previous != null) _queue = previous;
    return _refresh(force: true);
  }

  /// Ends the advertisement without clearing the presence. Completes when no
  /// publication is in flight.
  Future<void> detach() {
    isActive = false;
    unawaited(_events?.cancel());
    return _queue;
  }

  @override
  Future<void> update(RichPresence presence) async {
    if (!isActive) return;
    _presence = presence;
    await _refresh();
  }

  @override
  Future<void> stop() async {
    if (!isActive) return;
    await (_queue = detach().then((_) async {
      if (!_replaced) lastResult = await _clear();
    }));
  }

  /// The game published or cleared the presence itself.
  void presenceReplaced() => _replaced = true;

  /// Takes over a newer state of the lobby, already tagged.
  void lobbyChanged(Lobby lobby) {
    if (!isActive || !isFor(lobby)) return;
    _lobby = lobby;
    unawaited(_refresh());
  }

  /// Whether [lobby] is the advertised one.
  bool isFor(Lobby lobby) =>
      lobby.id == _lobby.id && lobby.providerId == _lobby.providerId;

  /// Publishes again, for providers that have just signed in.
  Future<void> republish() async {
    if (isActive && !_replaced) await _refresh(force: true);
  }

  void _onEvent(GameServiceEvent event) {
    if (event is! LobbyEvent || event.lobby.id != _lobby.id) return;
    _lobby = _tag(event.lobby);
    unawaited(event is LobbyClosedEvent ? stop() : _refresh());
  }

  /// Publishes the current state, skipping it if already ended or unchanged.
  Future<void> _refresh({bool force = false}) =>
      _queue = _queue.then((_) async {
        final next = _compose();
        if (!force && (!isActive || next == _published)) return;
        _replaced = false;
        lastResult = await _publish(next);
        // A failed publication is retried by the next event.
        _published = lastResult.allSucceeded ? next : null;
      });

  RichPresence _compose() => _presence.copyWith(
    partyId: _lobby.id,
    partySize: _lobby.size,
    partyMax: _lobby.maxMembers,
    joinToken: _joinToken ?? _lobby.joinToken,
  );
}
