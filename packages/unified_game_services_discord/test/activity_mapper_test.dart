import 'package:test/test.dart';
import 'package:unified_game_services_discord/src/activity_mapper.dart';
import 'package:unified_game_services_discord/src/discord_types.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

void main() {
  final start = DateTime.utc(2026);
  final lobby = RichPresence(
    state: 'In lobby',
    details: 'Ranked',
    startedAt: start,
    partyId: 'L1',
    partySize: 2,
    partyMax: 4,
    joinToken: 'tok',
  );

  Matcher argumentErrorWithout(String secret) => throwsA(
    isA<ArgumentError>().having(
      (e) => '$e'.contains(secret),
      'leaks the token',
      isFalse,
    ),
  );

  test('maps text, start time, party and join secret', () {
    final json = activityJson(lobby);
    expect(json['state'], 'In lobby');
    expect(json['details'], 'Ranked');
    expect(json['timestamps'], {'start': start.millisecondsSinceEpoch});
    expect((json['party']! as Map)['size'], [2, 4]);
    expect(json['secrets'], {'join': 'tok'});
  });

  test('sends only the state when there is nothing else', () {
    expect(activityJson(const RichPresence(state: 'Menu', details: '')), {
      'state': 'Menu',
    });
  });

  test('hashes the party id, so it never equals the secret', () {
    Object? id(RichPresence p) => (activityJson(p)['party']! as Map)['id'];
    // SHA-256 of "L1".
    expect(id(lobby), matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(id(lobby), id(lobby.copyWith(partySize: 3, joinToken: 'other')));
    expect(id(lobby.copyWith(joinToken: 'L1')), isNot('L1'));
  });

  test('party privacy is private unless asked for', () {
    Object? privacy(bool open) =>
        (activityJson(lobby, publicParty: open)['party']! as Map)['privacy'];
    expect(privacy(false), 0);
    expect(privacy(true), 1);
  });

  test('omits the secret of a full party, keeping its size', () {
    final json = activityJson(lobby.copyWith(partySize: 4));
    expect(json, isNot(contains('secrets')));
    expect((json['party']! as Map)['size'], [4, 4]);
  });

  test('omits the party when size or max is missing', () {
    expect(
      activityJson(const RichPresence(state: 'Hi', partySize: 2)),
      isNot(contains('party')),
    );
  });

  test('a join token needs the whole party', () {
    expect(
      () => activityJson(const RichPresence(state: 'Hi', joinToken: 'tok')),
      throwsArgumentError,
    );
  });

  test('accepts 128 characters in a token, not 129, without leaking it', () {
    final long = 'ñ' * 128;
    expect(activityJson(lobby.copyWith(joinToken: long))['secrets'], {
      'join': long,
    });
    expect(
      () => activityJson(lobby.copyWith(joinToken: '${long}x')),
      argumentErrorWithout(long),
    );
  });

  test('rejects text Discord would reject', () {
    for (final text in ['', 'x', 'x' * 129]) {
      expect(
        () => activityJson(RichPresence(state: text)),
        throwsArgumentError,
        reason: '${text.length} characters',
      );
    }
  });

  test('maps images and buttons', () {
    final json = activityJson(
      const RichPresence(state: 'Menu'),
      assets: const DiscordAssets(largeImage: 'map', largeText: 'Dust'),
      buttons: [DiscordButton(label: 'Web', url: Uri.parse('https://a.dev'))],
    );
    expect(json['assets'], {'large_image': 'map', 'large_text': 'Dust'});
    expect(json['buttons'], [
      {'label': 'Web', 'url': 'https://a.dev'},
    ]);
  });

  test('drops buttons while a join secret is present; allows at most 2', () {
    final button = DiscordButton(label: 'W', url: Uri.parse('https://a.dev'));
    expect(activityJson(lobby, buttons: [button]), isNot(contains('buttons')));
    expect(
      () => activityJson(lobby, buttons: [button, button, button]),
      throwsArgumentError,
    );
  });
}
