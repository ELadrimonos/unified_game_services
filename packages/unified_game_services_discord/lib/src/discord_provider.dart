import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'activity_mapper.dart';
import 'discord_types.dart';
import 'ipc/ipc_transport.dart';
import 'ipc/platform_connector.dart';
import 'ipc/rpc_client.dart';
import 'launch_registration.dart';
import 'send_limiter.dart';

/// Discord rich presence, game invites and joins, through the Discord client
/// running on the player's computer.
///
/// Desktop only. Supports [GameCapability.presence]; lobbies live in another
/// provider and Discord only advertises them. Publish a [RichPresence] with
/// `partyId`, `partySize`, `partyMax` and `joinToken` (the facade's
/// `advertiseLobby` does it for you) and friends can join from Discord. The
/// friend's game then receives a [JoinRequestedEvent] on [events].
///
/// Discord is optional: [signIn] throws [SignInFailedException] when it is not
/// running, and the game should carry on. Once signed in, the provider
/// reconnects by itself if Discord restarts and publishes the last presence
/// again.
///
/// Discord does not show the activity of a player who turned off activity
/// sharing, and reports no error.
class DiscordProvider extends UnifiedGameServicesPlatform {
  /// Creates the provider for the application [applicationId], the public
  /// number under "General Information" in the Developer Portal.
  ///
  /// [publicParty] marks advertised parties as public. By default they are
  /// private and people outside an invite have to ask to join (see
  /// [joinRequests]).
  ///
  /// Throws [UnsupportedError] outside desktop (see [isSupported]) and
  /// [ArgumentError] if [applicationId] is not a number of 17 to 20 digits.
  DiscordProvider({required String applicationId, bool publicParty = false})
    : this._(applicationId, publicParty, () => connectPlatform());

  /// Creates a provider that reaches Discord through [connector].
  @visibleForTesting
  DiscordProvider.withConnector({
    required String applicationId,
    required IpcConnector connector,
    bool publicParty = false,
  }) : this._(applicationId, publicParty, connector);

  DiscordProvider._(this.applicationId, this.publicParty, this._connect) {
    if (!isSupported) {
      throw UnsupportedError(
        'DiscordProvider is desktop-only (Windows, macOS, Linux).',
      );
    }
    if (!RegExp(r'^\d{17,20}$').hasMatch(applicationId)) {
      throw ArgumentError.value(
        applicationId,
        'applicationId',
        'must be the numeric Application ID from the Developer Portal',
      );
    }
  }

  /// Whether the current platform is Windows, macOS or Linux.
  static bool get isSupported =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static const _maxRetryDelay = Duration(seconds: 30);
  static const _heldJoinLifetime = Duration(seconds: 180);
  static const _repeatedJoinWindow = Duration(seconds: 2);

  /// The Discord application id.
  final String applicationId;

  /// Whether advertised parties are public.
  final bool publicParty;

  final IpcConnector _connect;
  late final _events = StreamController<GameServiceEvent>.broadcast(
    onListen: () => scheduleMicrotask(_deliverHeldJoin),
  );
  final _joinRequests = StreamController<DiscordJoinRequest>.broadcast();
  late final _limiter = SendLimiter(_sendActivity);

  /// Changes on every sign-out, so work started before it can tell.
  var _session = 0;
  Future<PlayerProfile>? _signingIn;
  PlayerProfile? _player;

  /// `null` while signed out or reconnecting.
  RpcClient? _client;
  Timer? _retry;
  Map<String, Object?>? _activity;

  JoinRequestedEvent? _heldJoin;
  Timer? _heldJoinExpiry;
  String? _lastJoinToken;
  Timer? _lastJoinExpiry;

  /// Always `discord`.
  @override
  String get providerId => 'discord';

  @override
  Set<GameCapability> get capabilities => const {GameCapability.presence};

  /// Sign-in, presence and join events.
  ///
  /// When Discord launches the game for an accepted invite, the join can arrive
  /// before anybody listens. The latest one is then kept for the first
  /// listener, for up to 180 seconds.
  @override
  Stream<GameServiceEvent> get events => _events.stream;

  /// People asking to join the player's party. Discord-specific, not part of
  /// the unified interface.
  Stream<DiscordJoinRequest> get joinRequests => _joinRequests.stream;

  // ─── Authentication ──────────────────────────────────────────────────────

  /// Connects to the local Discord client and returns its user.
  ///
  /// Shows no prompt. Throws [SignInFailedException] if Discord is not running
  /// or does not accept the application.
  @override
  Future<PlayerProfile?> signIn() async =>
      _player ?? await (_signingIn ??= _signIn(_session));

  Future<PlayerProfile> _signIn(int session) async {
    try {
      final player = await _open(session);
      _emit(UserSignedInEvent(player: player, timestamp: DateTime.now()));
      return player;
    } catch (e) {
      throw SignInFailedException('Could not connect to Discord.', e);
    } finally {
      if (session == _session) _signingIn = null;
    }
  }

  Future<PlayerProfile> _open(int session) async {
    final transport = await _connect();
    if (session != _session) {
      await transport.close();
      throw StateError('Signed out while connecting');
    }
    final client = await RpcClient.connect(transport, applicationId);
    try {
      await client.command('SUBSCRIBE', evt: 'ACTIVITY_JOIN');
      await client.command('SUBSCRIBE', evt: 'ACTIVITY_JOIN_REQUEST');
      if (session != _session) throw StateError('Signed out while connecting');
    } catch (_) {
      await client.close();
      rethrow;
    }
    _client = client;
    client.dispatches.listen(_onDispatch);
    unawaited(
      client.done.then((_) {
        if (session != _session) return;
        _client = null;
        _reconnect(session, const Duration(seconds: 1));
      }),
    );
    return _player = _profile(client.user);
  }

  void _reconnect(int session, Duration delay) {
    _retry = Timer(delay, () async {
      try {
        await _open(session);
        if (_activity != null) _limiter.send().ignore();
      } catch (_) {
        if (session != _session) return;
        final next = delay * 2;
        _reconnect(session, next > _maxRetryDelay ? _maxRetryDelay : next);
      }
    });
  }

  /// Disconnects from Discord, which removes the presence.
  @override
  Future<void> signOut() async {
    _session++;
    final client = _client;
    final wasSignedIn = _player != null;
    _signingIn = null;
    _client = null;
    _player = null;
    _activity = null;
    _limiter.reset();
    _retry?.cancel();
    _heldJoinExpiry?.cancel();
    _heldJoin = null;
    _lastJoinExpiry?.cancel();
    _lastJoinToken = null;
    await client?.close();
    if (wasSignedIn) _emit(UserSignedOutEvent(timestamp: DateTime.now()));
  }

  /// Whether [signIn] succeeded. Stays `true` while reconnecting.
  @override
  Future<bool> isSignedIn() async => _player != null;

  @override
  Future<PlayerProfile?> getCurrentPlayer() async => _player;

  // ─── Rich presence ───────────────────────────────────────────────────────

  /// Publishes [presence] as the player's Discord activity.
  ///
  /// See [setActivity], which also takes images and buttons.
  @override
  Future<void> setPresence(RichPresence presence) => setActivity(presence);

  /// Publishes [presence] with [assets] and up to two [buttons].
  /// Discord-specific, not part of the unified interface.
  ///
  /// Discord allows 5 updates per 20 seconds. Updates over that limit, or made
  /// while reconnecting, complete at once; the latest is sent when possible.
  ///
  /// [RichPresence.joinToken] needs `partyId`, `partySize` and `partyMax`. It
  /// is left out while the party is full. [buttons] are left out while people
  /// can join, because Discord rejects both together.
  ///
  /// Throws [ArgumentError] when a text is not 2 to 128 characters long or the
  /// token is over 128, [NotSignedInException] before [signIn], and
  /// [PlatformOperationException] if Discord rejects the activity.
  Future<void> setActivity(
    RichPresence presence, {
    DiscordAssets? assets,
    List<DiscordButton> buttons = const [],
  }) async {
    final activity = activityJson(
      presence,
      publicParty: publicParty,
      assets: assets,
      buttons: buttons,
    );
    await _publish(activity);
    _emit(PresenceChangedEvent(presence: presence, timestamp: DateTime.now()));
  }

  /// Removes the player's activity.
  @override
  Future<void> clearPresence() async {
    await _publish(null);
    _emit(PresenceChangedEvent(timestamp: DateTime.now()));
  }

  Future<void> _publish(Map<String, Object?>? activity) async {
    if (_player == null) throw const NotSignedInException();
    _activity = activity;
    // While reconnecting, _reconnect publishes the stored activity.
    if (_client != null) await _limiter.send();
  }

  Future<void> _sendActivity() async => _client?.command(
    'SET_ACTIVITY',
    args: {'pid': pid, 'activity': _activity},
  );

  // ─── Joins ───────────────────────────────────────────────────────────────

  void _onDispatch(RpcDispatch dispatch) {
    switch (dispatch) {
      case (event: 'ACTIVITY_JOIN', data: {'secret': final String token}):
        _onJoin(token);
      case (
            event: 'ACTIVITY_JOIN_REQUEST',
            data: {'user': final Map<String, Object?> user},
          )
          when !_joinRequests.isClosed:
        _joinRequests.add(
          DiscordJoinRequest(
            _profile(user),
            (accepted) => _answer('${user['id']}', accepted),
          ),
        );
    }
  }

  void _onJoin(String token) {
    // Discord can deliver the same join twice.
    if (token == _lastJoinToken) return;
    _lastJoinToken = token;
    _lastJoinExpiry?.cancel();
    _lastJoinExpiry = Timer(_repeatedJoinWindow, () => _lastJoinToken = null);

    final event = JoinRequestedEvent(
      joinToken: token,
      providerId: providerId,
      timestamp: DateTime.now(),
    );
    if (_events.hasListener) {
      _emit(event);
      return;
    }
    _heldJoin = event;
    _heldJoinExpiry?.cancel();
    _heldJoinExpiry = Timer(_heldJoinLifetime, () => _heldJoin = null);
  }

  void _deliverHeldJoin() {
    final event = _heldJoin;
    if (event == null || !_events.hasListener) return;
    _heldJoin = null;
    _heldJoinExpiry?.cancel();
    _emit(event);
  }

  Future<void> _answer(String userId, bool accepted) async {
    final client = _client;
    if (client == null) {
      throw const NetworkException('Not connected to Discord');
    }
    // The documented CLOSE_ACTIVITY_REQUEST is not a valid command.
    await client.command(
      accepted ? 'SEND_ACTIVITY_JOIN_INVITE' : 'CLOSE_ACTIVITY_JOIN_REQUEST',
      args: {'user_id': userId},
    );
  }

  // ─── Launch ──────────────────────────────────────────────────────────────

  /// Lets Discord start the game when the player accepts an invite while it is
  /// closed. Discord-specific, not part of the unified interface.
  ///
  /// Registers the `discord-<application id>` protocol for the current user:
  /// in the registry on Windows, and with a `.desktop` file on Linux. It runs
  /// [command], or the Steam game [steamAppId], or by default the current
  /// executable. Call it on every start, so it follows the game if it moves.
  /// Once running, sign in and listen to [events] to get the join.
  ///
  /// Works without [signIn]. Throws [UnsupportedError] on macOS, where the app
  /// declares the URL scheme in its `Info.plist`; [ArgumentError] if both
  /// arguments are given or [command] is not a single line; and
  /// [PlatformOperationException] if the registration fails.
  Future<void> registerLaunchCommand({String? command, int? steamAppId}) =>
      LaunchRegistration().register(
        applicationId,
        command: command,
        steamAppId: steamAppId,
      );

  // ─── Lifecycle ───────────────────────────────────────────────────────────

  @override
  Future<void> dispose() async {
    await signOut();
    // Not awaited: they only complete once listeners are gone.
    unawaited(_events.close());
    unawaited(_joinRequests.close());
  }

  void _emit(GameServiceEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  PlayerProfile _profile(Map<String, Object?> user) {
    final id = '${user['id']}';
    final avatar = user['avatar'];
    return PlayerProfile(
      id: id,
      displayName: '${user['global_name'] ?? user['username'] ?? id}',
      avatarUrl: avatar == null
          ? null
          : 'https://cdn.discordapp.com/avatars/$id/$avatar.png',
      providerId: providerId,
    );
  }
}
