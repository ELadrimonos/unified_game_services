import 'package:test/test.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';
// The analyzer resolves the web stub through the public entry point; these
// tests need the real provider.
import 'package:unified_game_services_steam/src/unified_game_services_steam_base.dart';

import 'fake_ugc_backend.dart';

void main() {
  test('the provider delegates Workshop calls to the backend', () async {
    final fake = FakeUgcBackend()
      ..subscribed = [7]
      ..states[7] = 1 | 4
      ..installs[7] = (folder: '/x', sizeOnDisk: 1, timestamp: 0);
    final p = SteamProvider(appId: 480)..debugUseWorkshopBackend(fake);
    expect(p.getSubscribedWorkshopItems(), [const WorkshopItemId(7)]);
    expect(p.getWorkshopItemState(const WorkshopItemId(7)).isInstalled, isTrue);
    expect(
      (await p.downloadWorkshopItem(const WorkshopItemId(7))).folder,
      '/x',
    );
    await p.favoriteWorkshopItem(const WorkshopItemId(7));
    await p.unfavoriteWorkshopItem(const WorkshopItemId(7));
    expect(fake.calls, ['favorite 7 true', 'favorite 7 false']);
  });

  test('workshopEvents relays backend events', () async {
    final fake = FakeUgcBackend();
    final p = SteamProvider(appId: 480)..debugUseWorkshopBackend(fake);
    final next = p.workshopEvents.first;
    fake.controller.add(const WorkshopSubscriptionsChanged());
    expect(await next, isA<WorkshopSubscriptionsChanged>());
  });

  test('dispose while a download waits fails it instead of hanging', () async {
    final fake = FakeUgcBackend()..states[7] = 1 | 8;
    final p = SteamProvider(appId: 480)..debugUseWorkshopBackend(fake);
    final pending = p.downloadWorkshopItem(const WorkshopItemId(7));
    final result = expectLater(
      pending,
      throwsA(isA<PlatformOperationException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await p.dispose();
    await result;
  });

  test('dispose releases the Workshop backend', () async {
    final fake = FakeUgcBackend();
    final p = SteamProvider(appId: 480)..debugUseWorkshopBackend(fake);
    await p.dispose();
    expect(fake.disposed, isTrue);
  });

  group('re-initialization after dispose', () {
    tearDown(() => SteamProvider.debugApiShutDown = false);

    test('fails clearly instead of using a shut-down SDK', () async {
      SteamProvider.debugApiShutDown = true;
      final p = SteamProvider(appId: 480);
      await expectLater(
        p.signIn(),
        throwsA(
          isA<PlatformOperationException>().having(
            (e) => e.message,
            'message',
            contains('dispose()'),
          ),
        ),
      );
    });
  });
}
