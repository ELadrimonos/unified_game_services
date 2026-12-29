import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/discord_provider.dart';
import 'package:unified_game_services_discord/src/discord_types.dart';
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

  void join(String secret) =>
      discord.dispatch('ACTIVITY_JOIN', {'secret': secret});

  List<String> tokens(List<GameServiceEvent> events) => [
    for (final e in events.whereType<JoinRequestedEvent>()) e.joinToken,
  ];

  /// Signs in inside a fake clock, where time only moves with `elapse`.
  void signedIn(void Function(FakeAsync async) body) => fakeAsync((async) {
    provider.signIn();
    async.flushMicrotasks();
    body(async);
    provider.dispose();
    async.flushMicrotasks();
  });

  test('a join in Discord becomes a JoinRequestedEvent', () {
    signedIn((async) {
      final events = <GameServiceEvent>[];
      provider.events.listen(events.add);
      join('tok');
      async.flushMicrotasks();
      final event = events.whereType<JoinRequestedEvent>().single;
      expect(event.joinToken, 'tok');
      expect(event.providerId, 'discord');
    });
  });

  test('ignores a join without a secret', () {
    signedIn((async) {
      final events = <GameServiceEvent>[];
      provider.events.listen(events.add);
      discord.dispatch('ACTIVITY_JOIN', {});
      async.flushMicrotasks();
      expect(events, isEmpty);
    });
  });

  test('the same token twice within 2 seconds emits one event', () {
    signedIn((async) {
      final events = <GameServiceEvent>[];
      provider.events.listen(events.add);
      join('tok');
      join('tok');
      join('other');
      async.flushMicrotasks();
      expect(tokens(events), ['tok', 'other']);
      async.elapse(const Duration(seconds: 3));
      join('other');
      async.flushMicrotasks();
      expect(tokens(events), ['tok', 'other', 'other']);
    });
  });

  test('holds the latest join until events has a listener', () {
    signedIn((async) {
      join('old');
      join('new');
      async.elapse(const Duration(seconds: 170));
      final events = <GameServiceEvent>[];
      final first = provider.events.listen(events.add);
      async.flushMicrotasks();
      expect(tokens(events), ['new']);
      first.cancel();
      provider.events.listen(events.add);
      async.flushMicrotasks();
      expect(tokens(events), ['new']);
    });
  });

  test('drops a held join after 180 seconds', () {
    signedIn((async) {
      join('tok');
      async.elapse(const Duration(seconds: 181));
      final events = <GameServiceEvent>[];
      provider.events.listen(events.add);
      async.flushMicrotasks();
      expect(tokens(events), isEmpty);
    });
  });

  group('Ask to Join', () {
    late DiscordJoinRequest request;

    void asked(void Function(FakeAsync async) body) => signedIn((async) {
      provider.joinRequests.listen((r) => request = r);
      discord.dispatch('ACTIVITY_JOIN_REQUEST', {
        'user': {'id': '9', 'username': 'leo'},
      });
      async.flushMicrotasks();
      expect(request.user.id, '9');
      expect(request.user.displayName, 'leo');
      body(async);
    });

    test('accept invites the user', () {
      asked((async) {
        request.accept();
        async.flushMicrotasks();
        expect(discord.commands('SEND_ACTIVITY_JOIN_INVITE').single['args'], {
          'user_id': '9',
        });
      });
    });

    test('a failed answer can be repeated', () {
      asked((async) {
        discord.errors['SEND_ACTIVITY_JOIN_INVITE'] = (code: 1, message: 'x');
        Object? error;
        request.accept().then<void>(
          (_) {},
          onError: (Object e) {
            error = e;
          },
        );
        async.flushMicrotasks();
        expect(error, isA<PlatformOperationException>());
        discord.errors.clear();
        request.accept();
        async.flushMicrotasks();
        expect(discord.commands('SEND_ACTIVITY_JOIN_INVITE'), hasLength(2));
      });
    });

    test('reject closes the request; it can only be answered once', () {
      asked((async) {
        request.reject();
        async.flushMicrotasks();
        expect(discord.commands('CLOSE_ACTIVITY_JOIN_REQUEST').single['args'], {
          'user_id': '9',
        });
        expect(request.accept, throwsStateError);
      });
    });
  });
}
