import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/discord_provider.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'fake_discord.dart';

void main() {
  late List<FakeDiscord> connections;
  late bool online;
  late int attempts;
  late DiscordProvider provider;

  setUp(() {
    connections = [];
    online = true;
    attempts = 0;
    provider = DiscordProvider.withConnector(
      applicationId: appId,
      connector: () async {
        attempts++;
        if (!online) throw const SocketException('none');
        connections.add(FakeDiscord());
        return connections.last;
      },
    );
  });

  void signedIn(void Function(FakeAsync async) body) => fakeAsync((async) {
    provider.signIn();
    async.flushMicrotasks();
    body(async);
    provider.dispose();
    async.flushMicrotasks();
    expect(async.pendingTimers, isEmpty);
  });

  RichPresence state(int i) => RichPresence(state: 'State $i');
  List<Object?> states(FakeDiscord d) => [
    for (final a in d.activities) a?['state'],
  ];

  test('rapid updates send at most 5 in 20 seconds and end on the last', () {
    signedIn((async) {
      var completed = 0;
      for (var i = 0; i < 10; i++) {
        provider.setPresence(state(i)).then((_) => completed++);
      }
      async.flushMicrotasks();
      expect(states(connections.single), [
        for (var i = 0; i < 5; i++) 'State $i',
      ]);
      expect(completed, 10);
      async.elapse(const Duration(milliseconds: 19900));
      expect(states(connections.single), hasLength(5));
      async.elapse(const Duration(milliseconds: 200));
      expect(states(connections.single), hasLength(6));
      expect(states(connections.single).last, 'State 9');
      async.elapse(const Duration(minutes: 1));
      expect(states(connections.single), hasLength(6));
    });
  });

  test('a delayed clear is sent too', () {
    signedIn((async) {
      for (var i = 0; i < 5; i++) {
        provider.setPresence(state(i));
      }
      provider.clearPresence();
      async.elapse(const Duration(seconds: 21));
      expect(states(connections.single), hasLength(6));
      expect(states(connections.single).last, isNull);
    });
  });

  test('reconnects with backoff and republishes the last activity', () {
    signedIn((async) {
      provider.setPresence(state(1));
      async.flushMicrotasks();
      online = false;
      connections.single.drop();
      async.flushMicrotasks();

      Object? error;
      provider
          .setPresence(state(2))
          .then<void>(
            (_) {},
            onError: (Object e) {
              error = e;
            },
          );
      bool? signedIn;
      provider.isSignedIn().then((v) => signedIn = v);
      async.flushMicrotasks();
      expect(error, isNull);
      expect(signedIn, isTrue);

      // Attempts after 1, 3, 7, 15, 31, 61, 91 seconds: capped at 30 apart.
      async.elapse(const Duration(seconds: 92));
      expect(attempts, 1 + 7);

      online = true;
      async.elapse(const Duration(seconds: 30));
      expect(connections, hasLength(2));
      expect(connections.last.commands('SUBSCRIBE'), hasLength(2));
      expect(states(connections.last), ['State 2']);

      // The backoff starts over after a success.
      connections.last.drop();
      async.elapse(const Duration(milliseconds: 1100));
      expect(connections, hasLength(3));
      expect(states(connections.last), ['State 2']);
    });
  });

  test('does not republish a cleared presence', () {
    signedIn((async) {
      provider.setPresence(state(1));
      provider.clearPresence();
      async.flushMicrotasks();
      connections.single.drop();
      async.elapse(const Duration(seconds: 2));
      expect(connections, hasLength(2));
      expect(states(connections.last), isEmpty);
    });
  });

  test('signOut stops reconnecting, also while an attempt is running', () {
    signedIn((async) {
      online = false;
      connections.single.drop();
      async.elapse(const Duration(seconds: 5));
      provider.signOut();
      async.flushMicrotasks();
      final before = attempts;
      online = true;
      async.elapse(const Duration(minutes: 5));
      expect(attempts, before);

      provider.signIn();
      async.flushMicrotasks();
      connections.last.drop();
      async.elapse(const Duration(milliseconds: 999));
      async.elapse(const Duration(milliseconds: 1));
      provider.signOut();
      async.flushMicrotasks();
      expect(connections.last.closed, isTrue);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('dispose during signIn leaves no connection behind', () {
    fakeAsync((async) {
      provider.signIn().then<void>((_) {}, onError: (Object _) {});
      provider.dispose();
      async.flushMicrotasks();
      expect(connections.every((c) => c.closed), isTrue);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('dispose closes both streams and is repeatable', () async {
    await provider.signIn();
    final done = Future.wait<void>([
      provider.events.drain<void>(),
      provider.joinRequests.drain<void>(),
    ]);
    await provider.dispose();
    await provider.dispose();
    await done;
  });
}
