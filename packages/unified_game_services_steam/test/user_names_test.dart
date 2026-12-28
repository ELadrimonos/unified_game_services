import 'package:test/test.dart';
import 'package:unified_game_services_steam/src/user_names.dart';

void main() {
  const poll = Duration(milliseconds: 1);

  test('returns cached names without asking Steam', () async {
    final requested = <int>[];
    final names = await resolveUserNames(
      [1, 1],
      read: (id) => 'Ana',
      request: requested.add,
    );
    expect(names, {1: 'Ana'});
    expect(requested, isEmpty);
  });

  test('requests unknown users once and waits for them', () async {
    final requested = <int>[];
    var reads = 0;
    final names = await resolveUserNames(
      [1, 2],
      read: (id) => id == 1
          ? 'Ana'
          : ++reads < 4
          ? '[unknown]'
          : 'Leo',
      request: requested.add,
      pollInterval: poll,
    );
    expect(names, {1: 'Ana', 2: 'Leo'});
    expect(requested, [2]);
  });

  test('leaves out users that never load', () async {
    final names = await resolveUserNames(
      [1, 2],
      read: (id) => id == 1 ? 'Ana' : '',
      request: (_) {},
      timeout: const Duration(milliseconds: 10),
      pollInterval: poll,
    );
    expect(names, {1: 'Ana'});
  });

  test('stops reading once cancelled', () async {
    var reads = 0;
    final names = await resolveUserNames(
      [1],
      read: (_) {
        reads++;
        return '';
      },
      request: (_) {},
      isCancelled: () => true,
      pollInterval: poll,
    );
    expect(names, isEmpty);
    expect(reads, 1);
  });
}
