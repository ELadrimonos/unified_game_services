import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/ipc/frame_codec.dart';
import 'package:unified_game_services_discord/src/discord_provider.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'fake_discord.dart';

void main() {
  late FakeDiscord discord;
  late DiscordProvider provider;

  setUp(() {
    discord = FakeDiscord();
    provider = DiscordProvider.withConnector(
      applicationId: appId,
      connector: () async => discord,
    );
  });
  tearDown(() => provider.dispose());

  test('declares its id and only presence', () {
    expect(provider.providerId, ProviderId.discord);
    expect(provider.capabilities, {GameCapability.presence});
  });

  test('rejects an application id that is not a number', () {
    expect(() => DiscordProvider(applicationId: '../x'), throwsArgumentError);
  });

  test(
    'signIn shakes hands, subscribes to joins and returns the user',
    () async {
      final events = <GameServiceEvent>[];
      provider.events.listen(events.add);
      final player = await provider.signIn();
      expect(discord.received.first.opcode, IpcOpcode.handshake);
      expect(discord.received.first.payload, {'v': 1, 'client_id': appId});
      expect(discord.commands('SUBSCRIBE').map((c) => c['evt']), [
        'ACTIVITY_JOIN',
        'ACTIVITY_JOIN_REQUEST',
      ]);
      expect(player?.id, '42');
      expect(player?.displayName, 'Ana');
      expect(
        player?.avatarUrl,
        'https://cdn.discordapp.com/avatars/42/abc.png',
      );
      expect(await provider.isSignedIn(), isTrue);
      expect(await provider.getCurrentPlayer(), player);
      await pumpEventQueue();
      expect(events.single, isA<UserSignedInEvent>());
    },
  );

  test('falls back to the username, without an avatar', () async {
    discord.user = {'id': '7', 'username': 'bob', 'avatar': null};
    final player = await provider.signIn();
    expect(player?.displayName, 'bob');
    expect(player?.avatarUrl, isNull);
  });

  test('signing in twice shares one connection', () async {
    await Future.wait([provider.signIn(), provider.signIn()]);
    await provider.signIn();
    expect(
      discord.received.where((f) => f.opcode == IpcOpcode.handshake),
      hasLength(1),
    );
  });

  group('signIn fails with SignInFailedException', () {
    test('when Discord is not running', () async {
      final offline = DiscordProvider.withConnector(
        applicationId: appId,
        connector: () => throw const SocketException('none'),
      );
      await expectLater(
        offline.signIn(),
        throwsA(isA<SignInFailedException>()),
      );
      expect(await offline.isSignedIn(), isFalse);
      expect(await offline.getCurrentPlayer(), isNull);
    });

    test('when Discord closes during the handshake', () async {
      discord.ready = false;
      final attempt = expectLater(
        provider.signIn(),
        throwsA(
          isA<SignInFailedException>().having(
            (e) => '$e',
            'reason',
            contains('Invalid Client ID'),
          ),
        ),
      );
      await pumpEventQueue();
      discord.push(IpcOpcode.close, {
        'code': 4000,
        'message': 'Invalid Client ID',
      });
      await attempt;
      expect(discord.closed, isTrue);
    });

    test('after 5 seconds of silence', () {
      fakeAsync((async) {
        discord.ready = false;
        Object? error;
        provider.signIn().then<void>(
          (_) {},
          onError: (Object e) {
            error = e;
          },
        );
        async.elapse(const Duration(milliseconds: 4900));
        expect(error, isNull);
        async.elapse(const Duration(milliseconds: 200));
        expect(error, isA<SignInFailedException>());
        expect(discord.closed, isTrue);
      });
    });
  });

  test('setPresence sends the activity with the pid and emits', () async {
    await provider.signIn();
    final events = <GameServiceEvent>[];
    provider.events.listen(events.add);
    const presence = RichPresence(state: 'In match');
    await provider.setPresence(presence);
    final args = discord.commands('SET_ACTIVITY').single['args']! as Map;
    expect(args['pid'], pid);
    expect(args['activity'], {'state': 'In match'});
    await provider.clearPresence();
    expect(discord.activities.last, isNull);
    await pumpEventQueue();
    expect(events.map((e) => (e as PresenceChangedEvent).presence), [
      presence,
      null,
    ]);
  });

  test('presence needs a sign-in', () {
    expect(
      provider.setPresence(const RichPresence(state: 'Hi')),
      throwsA(isA<NotSignedInException>()),
    );
    expect(provider.clearPresence(), throwsA(isA<NotSignedInException>()));
  });

  test("Discord's errors keep their code", () async {
    await provider.signIn();
    discord.errors['SET_ACTIVITY'] = (code: 5005, message: 'nope');
    await expectLater(
      provider.setPresence(const RichPresence(state: 'Hi')),
      throwsA(
        isA<PlatformOperationException>()
            .having((e) => e.code, 'code', '5005')
            .having((e) => e.message, 'message', 'nope'),
      ),
    );
  });

  test('answers a ping with the same payload', () async {
    await provider.signIn();
    discord.push(IpcOpcode.ping, {'n': 1});
    await pumpEventQueue();
    expect(discord.received.last.opcode, IpcOpcode.pong);
    expect(discord.received.last.payload, {'n': 1});
  });

  test('signOut disconnects', () async {
    await provider.signIn();
    await provider.signOut();
    expect(discord.closed, isTrue);
    expect(await provider.isSignedIn(), isFalse);
  });
}
