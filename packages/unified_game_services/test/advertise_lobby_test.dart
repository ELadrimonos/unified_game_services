import 'dart:async';

import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:test/test.dart';
import 'package:unified_game_services/unified_game_services.dart';

class LobbyOwner extends UnifiedGameServicesPlatform
    with MockPlatformInterfaceMixin {
  final controller = StreamController<GameServiceEvent>.broadcast(sync: true);
  var disposed = false;

  @override
  String get providerId => 'backend';

  @override
  Set<GameCapability> get capabilities => const {GameCapability.lobbies};

  @override
  Stream<GameServiceEvent> get events => controller.stream;

  @override
  Future<PlayerProfile?> signIn() async => null;

  @override
  Future<void> leaveLobby(String lobbyId) async {}

  /// What the calls returning a lobby answer. They emit no event, like PlayFab
  /// and Steam when the change is the caller's own.
  Lobby? answer;

  @override
  Future<Lobby?> getLobby(String lobbyId) async => answer;

  @override
  Future<Lobby> updateLobby(
    String lobbyId, {
    Map<String, String?>? data,
    LobbyVisibility? visibility,
    int? maxMembers,
  }) async => answer!;

  @override
  Future<Lobby> setMemberData(String id, Map<String, String?> data) async =>
      answer!;

  @override
  Future<void> dispose() async => disposed = true;
}

class PresenceProvider extends UnifiedGameServicesPlatform
    with MockPlatformInterfaceMixin {
  PresenceProvider([this.owner]);

  final LobbyOwner? owner;

  /// Every published presence; `null` is a clear.
  final log = <RichPresence?>[];
  final controller = StreamController<GameServiceEvent>.broadcast();

  /// When set, the next publications wait for it.
  Completer<void>? gate;
  Object? error;
  bool? clearedAfterDispose;

  @override
  String get providerId => 'presence';

  @override
  Set<GameCapability> get capabilities => const {GameCapability.presence};

  @override
  Stream<GameServiceEvent> get events => controller.stream;

  @override
  Future<PlayerProfile?> signIn() async => null;

  @override
  Future<void> setPresence(RichPresence presence) async {
    // Like Discord, publishes in call order unless it is slow.
    if (gate case final gate?) await gate.future;
    if (error case final e?) throw e;
    log.add(presence);
  }

  @override
  Future<void> clearPresence() async {
    clearedAfterDispose = owner?.disposed;
    log.add(null);
  }

  @override
  Future<void> dispose() async {}
}

LobbyMember member(String id) => LobbyMember(
  player: PlayerProfile(id: id, displayName: id),
);

Lobby lobbyWith(int members, {String id = 'L1', int maxMembers = 4}) => Lobby(
  id: id,
  providerId: 'backend',
  joinToken: 'tok-$id',
  ownerId: 'p0',
  members: [for (var i = 0; i < members; i++) member('p$i')],
  maxMembers: maxMembers,
  visibility: LobbyVisibility.friendsOnly,
);

final now = DateTime(2026);

void main() {
  late LobbyOwner owner;
  late PresenceProvider presence;
  late UnifiedGameServices services;
  const inLobby = RichPresence(state: 'In lobby', details: 'Ranked');

  setUp(() {
    owner = LobbyOwner();
    presence = PresenceProvider(owner);
    services = UnifiedGameServices(providers: [owner, presence]);
  });

  void join(Lobby lobby) => owner.controller.add(
    LobbyMemberJoinedEvent(
      lobby: lobby,
      member: lobby.members.last,
      timestamp: now,
    ),
  );

  test('publishes the party and join token with the given presence', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    expect(presence.log, [
      const RichPresence(
        state: 'In lobby',
        details: 'Ranked',
        partyId: 'L1',
        partySize: 1,
        partyMax: 4,
        joinToken: 'tok-L1',
      ),
    ]);
    expect(ad.isActive, isTrue);
    expect(ad.lastResult.allSucceeded, isTrue);
  });

  test('follows members joining and leaving', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    join(lobbyWith(2));
    await pumpEventQueue();
    owner.controller.add(
      LobbyMemberLeftEvent(
        lobby: lobbyWith(1),
        member: member('p1'),
        timestamp: now,
      ),
    );
    await pumpEventQueue();
    expect(presence.log.map((p) => p?.partySize), [1, 2, 1]);
    expect(ad.lobby.size, 1);
  });

  test('ignores other lobbies', () async {
    await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    join(lobbyWith(3, id: 'L2'));
    await pumpEventQueue();
    expect(presence.log, hasLength(1));
  });

  test('does not republish when nothing visible changed', () async {
    await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    owner.controller.add(
      LobbyDataChangedEvent(
        lobby: lobbyWith(1).copyWith(data: {'map': 'x'}),
        timestamp: now,
      ),
    );
    await pumpEventQueue();
    expect(presence.log, hasLength(1));
  });

  test('update changes the text and keeps the party', () async {
    final ad = await services.advertiseLobby(lobbyWith(2), presence: inLobby);
    await ad.update(const RichPresence(state: 'In match'));
    expect(presence.log.last?.state, 'In match');
    expect(presence.log.last?.details, isNull);
    expect(presence.log.last?.partySize, 2);
  });

  test('clears presence when the lobby closes', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    owner.controller.add(LobbyClosedEvent(lobby: lobbyWith(0), timestamp: now));
    await pumpEventQueue();
    expect(presence.log.last, isNull);
    expect(ad.isActive, isFalse);
  });

  test('clears presence when the player leaves the lobby', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    await services.leaveLobby(lobbyWith(1, id: 'L2'));
    expect(ad.isActive, isTrue);
    await services.leaveLobby(ad.lobby);
    expect(presence.log.last, isNull);
    expect(ad.isActive, isFalse);
  });

  test('stop clears once and ends updates', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    await ad.stop();
    await ad.stop();
    await ad.update(inLobby);
    join(lobbyWith(2));
    await pumpEventQueue();
    expect(presence.log, hasLength(2));
    expect(presence.log.last, isNull);
  });

  test('a new advertisement replaces the previous without clearing', () async {
    final first = await services.advertiseLobby(
      lobbyWith(1),
      presence: inLobby,
    );
    final second = await services.advertiseLobby(
      lobbyWith(1, id: 'L2'),
      presence: inLobby,
    );
    await first.stop();
    join(lobbyWith(2));
    await pumpEventQueue();
    expect(presence.log.map((p) => p?.partyId), ['L1', 'L2']);
    expect(first.isActive, isFalse);
    expect(second.isActive, isTrue);
  });

  test('slow publications stay in order and end on the latest', () async {
    await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    final gate = presence.gate = Completer<void>();
    join(lobbyWith(2));
    join(lobbyWith(3));
    await pumpEventQueue();
    presence.gate = null;
    gate.complete();
    await pumpEventQueue();
    expect(presence.log.last?.partySize, 3);
  });

  test('a provider failure is data, and later updates still go out', () async {
    presence.error = StateError('offline');
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    expect(ad.lastResult.allSucceeded, isFalse);
    presence.error = null;
    join(lobbyWith(2));
    await pumpEventQueue();
    expect(ad.lastResult.allSucceeded, isTrue);
    expect(presence.log.single?.partySize, 2);
  });

  test("follows the game's own calls, which emit no event", () async {
    final ad = await services.advertiseLobby(lobbyWith(4), presence: inLobby);
    owner.answer = lobbyWith(4, maxMembers: 8);
    await services.updateLobby(ad.lobby, maxMembers: 8);
    await pumpEventQueue();
    expect(presence.log.last?.partyMax, 8);
    owner.answer = lobbyWith(5, maxMembers: 8);
    await services.setMemberData(ad.lobby, {'ready': 'true'});
    await pumpEventQueue();
    expect(presence.log.last?.partySize, 5);
    owner.answer = lobbyWith(6, maxMembers: 8);
    await services.refreshLobby(ad.lobby);
    await pumpEventQueue();
    expect(presence.log.last?.partySize, 6);
  });

  test('closing does not wipe a presence the game set meanwhile', () async {
    const menu = RichPresence(state: 'In menu');
    await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    owner.controller.stream.listen((_) => services.setPresence(menu));
    owner.controller.add(LobbyClosedEvent(lobby: lobbyWith(0), timestamp: now));
    await pumpEventQueue();
    expect(presence.log.last, menu);
  });

  test('stop clears again once the lobby replaced that presence', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    await services.setPresence(const RichPresence(state: 'Paused'));
    join(lobbyWith(2));
    await pumpEventQueue();
    await ad.stop();
    expect(presence.log.last, isNull);
  });

  test('a custom join token survives lobby changes', () async {
    await services.advertiseLobby(
      lobbyWith(1),
      presence: inLobby,
      joinToken: 'short',
    );
    join(lobbyWith(2));
    await pumpEventQueue();
    expect(presence.log.map((p) => p?.joinToken), ['short', 'short']);
  });

  test('signing in publishes a lobby that could not be shown', () async {
    presence.error = const NotSignedInException();
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    expect(presence.log, isEmpty);
    presence.error = null;
    await services.signIn();
    expect(presence.log.single?.partyId, 'L1');
    await ad.stop();
    await services.signIn();
    expect(presence.log.last, isNull);
  });

  test('never listens to providers that do not own the lobby', () async {
    await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    expect(owner.controller.hasListener, isTrue);
    expect(presence.controller.hasListener, isFalse);
  });

  test('needs a provider with presence', () {
    final alone = UnifiedGameServices(providers: [owner]);
    expect(
      alone.advertiseLobby(lobbyWith(1), presence: inLobby),
      throwsA(isA<CapabilityNotSupportedException>()),
    );
    expect(owner.controller.hasListener, isFalse);
  });

  test('dispose clears presence before disposing providers', () async {
    final ad = await services.advertiseLobby(lobbyWith(1), presence: inLobby);
    await services.dispose();
    expect(ad.isActive, isFalse);
    expect(presence.log.last, isNull);
    expect(presence.clearedAfterDispose, isFalse);
    expect(owner.controller.hasListener, isFalse);
  });

  test('is available on the global facade', () async {
    GameServices.initialize(providers: [owner, presence]);
    addTearDown(GameServices.reset);
    final ad = await GameServices.advertiseLobby(
      lobbyWith(1),
      presence: inLobby,
    );
    expect(ad.isActive, isTrue);
  });
}
